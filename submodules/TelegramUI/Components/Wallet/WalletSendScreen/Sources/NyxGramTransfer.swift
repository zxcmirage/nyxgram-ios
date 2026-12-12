import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import PresentationDataUtils
import AccountContext
import ComponentFlow
import AlertComponent
import AlertInputFieldComponent

/// NyxGram: sending Gram to a user through our server ledger, ported from Android
/// `GramWallet.nyxServerSend`: amount and comment, then the account cloud password, then
/// wallet.sendTransfer with the tmp password (`TelegramEngine.Wallet.nyxServerGramTransfer`).
/// The iOS wallet engine signs TON transfers locally; NyxGram keeps the keys on the server.
public func nyxPresentGramTransfer(context: AccountContext, peer: EnginePeer, initialAmountNano: Int64? = nil, present: @escaping (ViewController) -> Void, completed: @escaping () -> Void) {
    nyxPresentGramTransfer(context: context, recipient: .peer(peer), initialAmountNano: initialAmountNano, present: present, completed: completed)
}

/// NyxGram: who receives the Gram: a user (recipient_user_id) or a TON address (recipient_address, resolved by the server).
public enum NyxGramRecipient {
    case peer(EnginePeer)
    case address(String)
}

public func nyxPresentGramTransfer(context: AccountContext, recipient: NyxGramRecipient, initialAmountNano: Int64? = nil, present: @escaping (ViewController) -> Void, completed: @escaping () -> Void) {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = presentationData.strings

    func showError(_ code: String) {
        present(textAlertController(context: context, title: nil, text: nyxGramTransferErrorText(code), actions: [TextAlertAction(type: .defaultAction, title: strings.Common_OK, action: {})]))
    }

    let recipientTitle: String
    switch recipient {
    case let .peer(peer):
        if case let .user(user) = peer, user.botInfo != nil {
            showError("WALLET_SEND_USER_ONLY")
            return
        }
        guard case .user = peer, peer.id != context.account.peerId else {
            showError("WALLET_SEND_USER_ONLY")
            return
        }
        recipientTitle = peer.displayTitle(strings: strings, displayOrder: presentationData.nameDisplayOrder)
    case let .address(address):
        guard !address.isEmpty else {
            showError("WALLET_SEND_USER_ONLY")
            return
        }
        recipientTitle = address.count > 16 ? "\(address.prefix(6))…\(address.suffix(6))" : address
    }

    let _ = (context.engine.auth.twoStepAuthData()
    |> deliverOnMainQueue).startStandalone(next: { authData in
        if authData.currentPasswordDerivation == nil {
            showError("Чтобы отправлять Gram, включите облачный пароль: Настройки → Конфиденциальность → Облачный пароль")
            return
        }
        present(nyxGramAmountController(context: context, recipientTitle: recipientTitle, initialAmountNano: initialAmountNano, next: { amountNano, comment in
            present(nyxGramPasswordController(context: context, recipient: recipient, amountNano: amountNano, comment: comment, showError: showError, completed: completed))
        }))
    }, error: { _ in
        showError("NULL_ERROR")
    })
}

/// Android `nyxServerSend` error texts.
public func nyxGramTransferErrorText(_ code: String) -> String {
    switch code {
    case "BALANCE_TOO_LOW", "STARS_INSUFFICIENT":
        return "Недостаточно Gram на балансе"
    case "USER_ID_INVALID", "WALLET_SEND_USER_ONLY":
        return "Получатель не найден в NyxGram. Gram можно отправить только пользователю NyxGram"
    case "USER_IS_BLOCKED":
        return "Получатель ограничил вам отправку"
    case "WALLET_TRANSFER_DISABLED":
        return "Эти Gram пока нельзя перевести"
    case "TMP_PASSWORD_INVALID", "WALLET_TRANSFER_AUTH_REQUIRED":
        return "Подтверждение устарело, попробуйте ещё раз"
    case "NULL_ERROR":
        return "Не удалось отправить Gram, попробуйте ещё раз"
    default:
        return code
    }
}

/// "1,5" / "1.5" Gram -> nanograms; nil if not a positive amount with at most 9 decimals.
public func nyxParseGramAmount(_ text: String) -> Int64? {
    let normalized = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: " ", with: "")
    guard !normalized.isEmpty, normalized.allSatisfy({ $0.isNumber || $0 == "." }), normalized.filter({ $0 == "." }).count <= 1 else {
        return nil
    }
    let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
    let integerPart = parts.first.map(String.init) ?? ""
    var fractionPart = parts.count > 1 ? String(parts[1]) : ""
    guard fractionPart.count <= 9, integerPart.count <= 10 else {
        return nil
    }
    while fractionPart.count < 9 {
        fractionPart.append("0")
    }
    guard let whole = Int64(integerPart.isEmpty ? "0" : integerPart), let fraction = Int64(fractionPart) else {
        return nil
    }
    let (product, overflow) = whole.multipliedReportingOverflow(by: 1_000_000_000)
    guard !overflow else {
        return nil
    }
    let value = product + fraction
    return value > 0 ? value : nil
}

private func nyxGramAmountController(context: AccountContext, recipientTitle: String, initialAmountNano: Int64?, next: @escaping (Int64, String?) -> Void) -> ViewController {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = presentationData.strings

    let amountState = AlertInputFieldComponent.ExternalState()
    let commentState = AlertInputFieldComponent.ExternalState()

    let doneIsEnabled: Signal<Bool, NoError> = amountState.valueSignal
    |> map { value in
        return nyxParseGramAmount(value) != nil
    }

    var applyImpl: (() -> Void)?
    var content: [AnyComponentWithIdentity<AlertComponentEnvironment>] = []
    content.append(AnyComponentWithIdentity(
        id: "title",
        component: AnyComponent(AlertTitleComponent(title: "Перевод Gram"))
    ))
    content.append(AnyComponentWithIdentity(
        id: "text",
        component: AnyComponent(AlertTextComponent(content: .plain("Получатель: \(recipientTitle)\nБаланс: \(nyxFormatGramBalance(context.tonContext?.currentState?.balance.value))")))
    ))
    content.append(AnyComponentWithIdentity(
        id: "amount",
        component: AnyComponent(AlertInputFieldComponent(
            context: context,
            initialValue: initialAmountNano.flatMap(nyxGramAmountInputText),
            placeholder: "Сумма, Gram",
            characterLimit: 21,
            returnKeyType: .next,
            keyboardType: .decimalPad,
            autocapitalizationType: .none,
            autocorrectionType: .no,
            isInitiallyFocused: true,
            externalState: amountState,
            returnKeyAction: {
                commentState.activateInput()
            }
        ))
    ))
    content.append(AnyComponentWithIdentity(
        id: "comment",
        component: AnyComponent(AlertInputFieldComponent(
            context: context,
            placeholder: "Комментарий (необязательно)",
            characterLimit: 120,
            externalState: commentState,
            returnKeyAction: {
                applyImpl?()
            }
        ))
    ))

    var dismissImpl: (() -> Void)?
    let alertController = AlertScreen(
        configuration: AlertScreen.Configuration(allowInputInset: true),
        content: content,
        actions: [
            .init(title: strings.Common_Cancel),
            .init(title: "Далее", type: .default, action: {
                applyImpl?()
            }, autoDismiss: false, isEnabled: doneIsEnabled)
        ],
        updatedPresentationData: (presentationData, context.sharedContext.presentationData)
    )
    applyImpl = {
        guard let amountNano = nyxParseGramAmount(amountState.value) else {
            amountState.animateError()
            return
        }
        let comment = commentState.value.trimmingCharacters(in: .whitespacesAndNewlines)
        dismissImpl?()
        next(amountNano, comment.isEmpty ? nil : comment)
    }
    dismissImpl = { [weak alertController] in
        alertController?.dismiss(completion: nil)
    }
    return alertController
}

private func nyxGramPasswordController(context: AccountContext, recipient: NyxGramRecipient, amountNano: Int64, comment: String?, showError: @escaping (String) -> Void, completed: @escaping () -> Void) -> ViewController {
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let strings = presentationData.strings

    let inputState = AlertInputFieldComponent.ExternalState()
    let doneIsEnabled: Signal<Bool, NoError> = inputState.valueSignal
    |> map { value in
        return !value.isEmpty
    }
    let doneInProgressPromise = ValuePromise<Bool>(false)

    var applyImpl: (() -> Void)?
    var content: [AnyComponentWithIdentity<AlertComponentEnvironment>] = []
    content.append(AnyComponentWithIdentity(
        id: "title",
        component: AnyComponent(AlertTitleComponent(title: strings.Monetization_Withdraw_EnterPassword_Title))
    ))
    content.append(AnyComponentWithIdentity(
        id: "text",
        component: AnyComponent(AlertTextComponent(content: .plain("Подтвердите перевод облачным паролем.")))
    ))
    content.append(AnyComponentWithIdentity(
        id: "input",
        component: AnyComponent(AlertInputFieldComponent(
            context: context,
            placeholder: strings.Channel_OwnershipTransfer_PasswordPlaceholder,
            isSecureTextEntry: true,
            isInitiallyFocused: true,
            externalState: inputState,
            returnKeyAction: {
                applyImpl?()
            }
        ))
    ))

    var dismissImpl: (() -> Void)?
    let alertController = AlertScreen(
        configuration: AlertScreen.Configuration(allowInputInset: true),
        content: content,
        actions: [
            .init(title: strings.Common_Cancel),
            .init(title: "Отправить", type: .default, action: {
                applyImpl?()
            }, autoDismiss: false, isEnabled: doneIsEnabled, progress: doneInProgressPromise.get())
        ],
        updatedPresentationData: (presentationData, context.sharedContext.presentationData)
    )
    applyImpl = {
        doneInProgressPromise.set(true)
        let _ = (context.engine.auth.requestTemporaryTwoStepPasswordToken(password: inputState.value, period: 60, requiresBiometrics: false)
        |> deliverOnMainQueue).startStandalone(next: { token in
            var recipientPeerId: EnginePeer.Id?
            var recipientAddress: String?
            switch recipient {
            case let .peer(peer):
                recipientPeerId = peer.id
            case let .address(address):
                recipientAddress = address
            }
            let _ = (context.engine.wallet.nyxServerGramTransfer(recipientPeerId: recipientPeerId, recipientAddress: recipientAddress, amountNano: amountNano, comment: comment, tmpPassword: token.token)
            |> deliverOnMainQueue).startStandalone(error: { error in
                doneInProgressPromise.set(false)
                dismissImpl?()
                switch error {
                case let .server(code):
                    showError(code)
                }
            }, completed: {
                doneInProgressPromise.set(false)
                dismissImpl?()
                nyxRefreshBalances(context: context, peerIds: recipientPeerId.flatMap { [$0] } ?? [])
                completed()
            })
        }, error: { error in
            doneInProgressPromise.set(false)
            switch error {
            case .invalidPassword:
                inputState.animateError()
            case .limitExceeded:
                dismissImpl?()
                showError(strings.TwoStepAuth_FloodError)
            case .generic:
                dismissImpl?()
                showError(strings.Login_UnknownError)
            }
        })
    }
    dismissImpl = { [weak alertController] in
        alertController?.dismiss(completion: nil)
    }
    return alertController
}

/// NyxGram: Android re-requests the wallet state and invalidates transactions after every transfer,
/// purchase or withdrawal; on iOS the Gram balance lives in tonContext (payments.getStarsStatus ton),
/// Stars in starsContext and the profile pill in the cached user full (walletCard).
public func nyxRefreshBalances(context: AccountContext, peerIds: [EnginePeer.Id] = []) {
    context.tonContext?.load(force: true)
    context.starsContext?.load(force: true)
    context.account.viewTracker.forceUpdateCachedPeerData(peerId: context.account.peerId)
    for peerId in peerIds where peerId != context.account.peerId {
        context.account.viewTracker.forceUpdateCachedPeerData(peerId: peerId)
    }
}

/// Android GramWallet.formatGramsBalance(amount, false): truncated, two decimals from one Gram, three below.
public func nyxFormatGramBalance(_ nano: Int64?) -> String {
    guard let nano else {
        return "—"
    }
    let magnitude = nano.magnitude
    let overOne = magnitude >= 1_000_000_000
    let decimals = overOne ? 2 : 3
    let integerPart = magnitude / 1_000_000_000
    var fraction = String(String(format: "%09llu", magnitude % 1_000_000_000).prefix(decimals))
    while fraction.hasSuffix("0") {
        fraction.removeLast()
    }
    var text = String(integerPart)
    var offset = text.count - 3
    while offset > 0 {
        text.insert(",", at: text.index(text.startIndex, offsetBy: offset))
        offset -= 3
    }
    if !fraction.isEmpty {
        text += "." + fraction
    }
    return (nano < 0 ? "-" : "") + text + " Gram"
}

private func nyxGramAmountInputText(_ nano: Int64) -> String? {
    guard nano > 0 else {
        return nil
    }
    var fraction = String(format: "%09lld", nano % 1_000_000_000)
    while fraction.hasSuffix("0") {
        fraction.removeLast()
    }
    return fraction.isEmpty ? "\(nano / 1_000_000_000)" : "\(nano / 1_000_000_000).\(fraction)"
}
