import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import ComponentFlow
import TelegramCore
import AccountContext
import TelegramPresentationData
import TelegramUIPreferences
import TextFormat
import LocalizedPeerData
import UrlEscaping
import TelegramStringFormatting
import WallpaperBackgroundNode
import ReactionSelectionNode
import AnimatedStickerNode
import TelegramAnimatedStickerNode
import ChatControllerInteraction
import ShimmerEffect
import Markdown
import ChatMessageBubbleContentNode
import ChatMessageItemCommon
import TextNodeWithEntities
import GiftItemComponent
import EmojiTextAttachmentView

private func attributedServiceMessageString(theme: ChatPresentationThemeData, strings: PresentationStrings, nameDisplayOrder: PresentationPersonNameOrder, dateTimeFormat: PresentationDateTimeFormat, message: EngineMessage, accountPeerId: EnginePeer.Id) -> NSAttributedString? {
    return universalServiceMessageString(presentationData: (theme.theme, theme.wallpaper), strings: strings, nameDisplayOrder: nameDisplayOrder, dateTimeFormat: dateTimeFormat, message: message, accountPeerId: accountPeerId, forChatList: false, forForumOverview: false, forAdditionalServiceMessage: true)
}

// NyxGram: the "offer" card of the Android client (NyxOfferCard): the gift's backdrop as the card,
// who offers, the price large (Gram in blue), about how much in rubles, the gift and the status, a ribbon "оффер".
private func nyxOfferNumber(_ value: Double) -> String {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "ru")
    formatter.numberStyle = .decimal
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = value == value.rounded(.down) ? 0 : 2
    formatter.roundingMode = .halfEven
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
}

private func nyxOfferRubles(_ rub: Double) -> String {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "ru")
    formatter.numberStyle = .decimal
    formatter.minimumFractionDigits = rub >= 100.0 ? 0 : 2
    formatter.maximumFractionDigits = rub >= 100.0 ? 0 : 2
    formatter.roundingMode = .halfEven
    return (formatter.string(from: NSNumber(value: rub)) ?? "\(rub)") + " ₽"
}

private func nyxOfferCardText(incoming: Bool, peerFirstName: String?, amount: CurrencyAmount, gift: StarGift.UniqueGift, expireDate: Int32, isAccepted: Bool, isDeclined: Bool, now: Int32) -> NSAttributedString {
    let dim = UIColor(white: 1.0, alpha: 0xB3 / 255.0)
    let result = NSMutableAttributedString()
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    func add(_ text: String, size: CGFloat, bold: Bool, color: UIColor) {
        result.append(NSAttributedString(string: text, attributes: [.font: bold ? Font.bold(size) : Font.regular(size), .foregroundColor: color, .paragraphStyle: paragraph]))
    }
    let base: CGFloat = 13.0
    let who: String
    if !incoming {
        who = "Ваше предложение"
    } else if let name = peerFirstName, !name.isEmpty {
        who = name + " предлагает купить"
    } else {
        who = "Предложение о покупке"
    }
    add(who, size: base, bold: false, color: dim)
    add("\n", size: base, bold: false, color: dim)
    let rub: Double
    switch amount.currency {
    case .ton:
        let value = Double(amount.amount.value) / 1_000_000_000.0
        add(nyxOfferNumber(value) + " ", size: base * 1.9, bold: true, color: .white)
        add("Gram", size: base * 1.9, bold: true, color: UIColor(rgb: 0x6CB6FF))
        rub = value * 2.0
    case .stars:
        let value = Double(amount.amount.value)
        add("⭐", size: base * 1.15, bold: false, color: .white)
        add(" " + nyxOfferNumber(value.rounded(.down)), size: base * 1.9, bold: true, color: .white)
        rub = value * 7.0 / 1000.0
    }
    add("\n", size: base, bold: false, color: dim)
    add("~" + nyxOfferRubles(rub), size: base, bold: false, color: dim)
    add("\n\n", size: base, bold: false, color: dim)
    var title = gift.title
    if gift.number > 0 {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = " "
        formatter.usesGroupingSeparator = true
        title += " #" + (formatter.string(from: NSNumber(value: gift.number)) ?? "\(gift.number)")
    }
    add(title, size: base * 1.1, bold: true, color: .white)
    add("\n", size: base, bold: false, color: dim)
    let status: String
    if isAccepted {
        status = "Предложение принято"
    } else if isDeclined {
        status = "Предложение отклонено"
    } else {
        let left = max(0, expireDate - now)
        if left == 0 {
            status = "Предложение истекло"
        } else {
            let h = left / 3600
            let m = (left % 3600) / 60
            let t = h > 0 ? ("\(h) ч" + (m > 0 && h < 10 ? " \(m) мин" : "")) : "\(max(1, m)) мин"
            status = "Предложение · истекает через " + t
        }
    }
    add(status, size: base, bold: false, color: dim)
    return result
}

// Android StarGiftPatterns TYPE_GIFT: x, y, size (dp from the card's middle), alpha
private let nyxOfferPatternLocations: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
    (-0.83, -52.16, 12.33, 0.2), (26.66, -40.33, 16.0, 0.2), (44.16, -20.5, 12.33, 0.2), (53.0, 7.33, 16.0, 0.2),
    (31.0, 23.66, 14.66, 0.2), (0.0, 32.0, 13.33, 0.2), (-29.0, 23.66, 14.0, 0.2), (-53.0, 7.33, 16.0, 0.2),
    (-44.5, -20.16, 12.33, 0.2), (-27.33, -40.33, 16.0, 0.2), (43.66, 50.0, 14.66, 0.2), (-41.66, 48.0, 14.66, 0.2)
]

public class ChatMessageGiftOfferBubbleContentNode: ChatMessageBubbleContentNode {
    private let nyxPatternContainer = CALayer()
    private var nyxPatternLayers: [InlineStickerItemLayer] = []
    private var nyxPatternKey: (Int64, UInt32)?
    private let nyxCardLayer = CAGradientLayer()
    private let nyxCardMask = CAShapeLayer()
    private let nyxRibbonClip = UIView()
    private let nyxRibbonView = UIView()
    private let nyxRibbonLabel = UILabel()
    private var mediaBackgroundContent: WallpaperBubbleBackgroundNode?
    private let titleNode: TextNode
    private let subtitleNode: TextNodeWithEntities
    private let giftIcon = ComponentView<Empty>()
        
    private var absoluteRect: (CGRect, CGSize)?
    
    private var isPlaying: Bool = false
    
    override public var disablesClipping: Bool {
        return true
    }
    
    override public var visibility: ListViewItemNodeVisibility {
        didSet {
            let wasVisible = oldValue != .none
            let isVisible = self.visibility != .none
            
            if wasVisible != isVisible {
                self.visibilityStatus = isVisible
                
                switch self.visibility {
                case .none:
                    self.subtitleNode.visibilityRect = nil
                case let .visible(_, subRect):
                    var subRect = subRect
                    subRect.origin.x = 0.0
                    subRect.size.width = 10000.0
                    self.subtitleNode.visibilityRect = subRect
                }
            }
        }
    }
    
    private var visibilityStatus: Bool? {
        didSet {
            if self.visibilityStatus != oldValue {
                self.updateVisibility()
            }
        }
    }
    
    private var fetchDisposable: Disposable?
    private var setupTimestamp: Double?
    
    private var cachedTonImage: (UIImage, UIColor)?
    
    required public init() {
        self.titleNode = TextNode()
        self.titleNode.isUserInteractionEnabled = false
        self.titleNode.displaysAsynchronously = false
        
        self.subtitleNode = TextNodeWithEntities()
        self.subtitleNode.textNode.isUserInteractionEnabled = false
        self.subtitleNode.textNode.displaysAsynchronously = false
        
        super.init()
        
        self.nyxCardLayer.type = .radial
        self.nyxCardLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        self.nyxCardLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        self.nyxCardLayer.mask = self.nyxCardMask
        self.nyxCardLayer.isHidden = true
        self.layer.addSublayer(self.nyxCardLayer)
        self.nyxCardLayer.addSublayer(self.nyxPatternContainer)
        self.nyxRibbonLabel.text = "оффер"
        self.nyxRibbonLabel.font = Font.semibold(11.0)
        self.nyxRibbonLabel.textColor = .white
        self.nyxRibbonLabel.textAlignment = .center
        self.nyxRibbonView.addSubview(self.nyxRibbonLabel)
        self.nyxRibbonClip.addSubview(self.nyxRibbonView)
        self.nyxRibbonClip.clipsToBounds = true
        self.nyxRibbonClip.layer.cornerRadius = 24.0
        self.nyxRibbonClip.isHidden = true
        self.nyxRibbonClip.isUserInteractionEnabled = false
        
        self.addSubnode(self.titleNode)
        self.addSubnode(self.subtitleNode.textNode)
    }
    
    required public init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        self.fetchDisposable?.dispose()
    }
        
    override public func asyncLayoutContent() -> (_ item: ChatMessageBubbleContentItem, _ layoutConstants: ChatMessageItemLayoutConstants, _ preparePosition: ChatMessageBubblePreparePosition, _ messageSelection: Bool?, _ constrainedSize: CGSize, _ avatarInset: CGFloat) -> (ChatMessageBubbleContentProperties, unboundSize: CGSize?, maxWidth: CGFloat, layout: (CGSize, ChatMessageBubbleContentPosition) -> (CGFloat, (CGFloat) -> (CGSize, (ListViewItemUpdateAnimation, Bool, ListViewItemApply?) -> Void))) {
        let makeTitleLayout = TextNode.asyncLayout(self.titleNode)
        let makeSubtitleLayout = TextNodeWithEntities.asyncLayout(self.subtitleNode)
                            
        return { [weak self] item, layoutConstants, _, _, _, _ in
            let contentProperties = ChatMessageBubbleContentProperties(hidesSimpleAuthorHeader: true, headerSpacing: 0.0, hidesBackground: .always, forceFullCorners: false, forceAlignment: .center)
                        
            return (contentProperties, nil, CGFloat.greatestFiniteMagnitude, { [weak self] constrainedSize, position in
                var giftSize = CGSize(width: 260.0, height: 240.0)
                var uniqueGift: StarGift.UniqueGift?
                
                let incoming: Bool
                if item.message.id.peerId == item.context.account.peerId && item.message.forwardInfo == nil {
                    incoming = true
                } else {
                    incoming = item.message.effectivelyIncoming(item.context.account.peerId)
                }
                
                let textColor = serviceMessageColorComponents(theme: item.presentationData.theme.theme, wallpaper: item.presentationData.theme.wallpaper).primaryText
                
                let text: String
                let additionalText: String
                
                var hasActionButtons = false
                var nyxCard: (inner: UIColor, outer: UIColor, pattern: UIColor, patternFile: TelegramMediaFile?, text: NSAttributedString)?
                if let action = item.message.media.first(where: { $0 is TelegramMediaAction }) as? TelegramMediaAction, case let .starGiftPurchaseOffer(gift, amount, expireDate, isAccepted, isDeclined) = action.action {
                    let currentTimestamp = Int32(CFAbsoluteTimeGetCurrent() + NSTimeIntervalSince1970)
                    
                    let priceString: String
                    switch amount.currency {
                    case .stars:
                        priceString = item.presentationData.strings.Notification_StarGiftOffer_Offer_Stars(Int32(clamping: amount.amount.value))
                    case .ton:
                        priceString = formatTonAmountText(amount.amount.value, dateTimeFormat: item.presentationData.dateTimeFormat, formatString: item.presentationData.strings.Currency_Grams)
                    }
                    
                    let peerName = item.message.peers[item.message.id.peerId].flatMap { EnginePeer($0) }?.compactDisplayTitle ?? ""
                    let giftTitle: String
                    if case let .unique(gift) = gift {
                        giftTitle = "\(gift.title) #\(formatCollectibleNumber(gift.number, dateTimeFormat: item.presentationData.dateTimeFormat))"
                        uniqueGift = gift
                    } else {
                        giftTitle = ""
                    }
                    
                    if incoming {
                        text = item.presentationData.strings.Notification_StarGiftOffer_Offer(peerName, priceString, giftTitle).string
                    } else {
                        text = item.presentationData.strings.Notification_StarGiftOffer_OfferYou(peerName, priceString, giftTitle).string
                    }
                    
                    if case let .unique(unique) = gift {
                        var patternFile: TelegramMediaFile?
                        for attribute in unique.attributes {
                            if case let .pattern(_, file, _) = attribute {
                                patternFile = file
                            }
                        }
                        for attribute in unique.attributes {
                            if case let .backdrop(_, _, innerColor, outerColor, patternColor, _, _) = attribute {
                                let firstName = item.message.peers[item.message.id.peerId].flatMap { EnginePeer($0) }.flatMap { peer -> String? in
                                    if case let .user(user) = peer {
                                        return user.firstName
                                    }
                                    return nil
                                }
                                nyxCard = (UIColor(rgb: UInt32(bitPattern: innerColor)), UIColor(rgb: UInt32(bitPattern: outerColor)), UIColor(rgb: UInt32(bitPattern: patternColor)), patternFile, nyxOfferCardText(incoming: incoming, peerFirstName: firstName, amount: amount, gift: unique, expireDate: expireDate, isAccepted: isAccepted, isDeclined: isDeclined, now: currentTimestamp))
                                break
                            }
                        }
                    }
                    
                    if isAccepted {
                        additionalText = item.presentationData.strings.Notification_StarGiftOffer_Status_Accepted
                    } else if isDeclined {
                        additionalText = item.presentationData.strings.Notification_StarGiftOffer_Status_Rejected
                    } else if expireDate > currentTimestamp {
                        func textForTimeout(_ value: Int32) -> String {
                            if value < 3600 {
                                let minutes = value / 60
                                return item.presentationData.strings.Notification_StarGiftOffer_Expiration_Minutes(minutes)
                            } else {
                                let hours = value / 3600
                                let minutes = (value % 3600) / 60
                                return item.presentationData.strings.Notification_StarGiftOffer_Expiration_Hours(hours) + item.presentationData.strings.Notification_StarGiftOffer_Expiration_Delimiter + item.presentationData.strings.Notification_StarGiftOffer_Expiration_Minutes(minutes)
                            }
                        }
                        let delta = expireDate - currentTimestamp
                        additionalText = item.presentationData.strings.Notification_StarGiftOffer_Status_Expires(textForTimeout(delta)).string

                        if incoming {
                            hasActionButtons = true
                        }
                    } else {
                        additionalText = item.presentationData.strings.Notification_StarGiftOffer_Status_Expired
                    }
                } else {
                    text = ""
                    additionalText = ""
                }
                
                let titleAttributedString = NSMutableAttributedString(attributedString: NSAttributedString(string: nyxCard != nil ? "" : additionalText, font: Font.regular(13.0), textColor: textColor, paragraphAlignment: .center))
              
                let (titleLayout, titleApply) = makeTitleLayout(TextNodeLayoutArguments(attributedString: titleAttributedString, backgroundColor: nil, maximumNumberOfLines: 0, truncationType: .end, constrainedSize: CGSize(width: giftSize.width - 32.0, height: CGFloat.greatestFiniteMagnitude), alignment: .center, cutout: nil, insets: UIEdgeInsets()))
                
                let attributedText = parseMarkdownIntoAttributedString(text, attributes: MarkdownAttributes(
                    body: MarkdownAttributeSet(font: Font.regular(13.0), textColor: textColor),
                    bold: MarkdownAttributeSet(font: Font.semibold(13.0), textColor: textColor),
                    link: MarkdownAttributeSet(font: Font.regular(13.0), textColor: textColor),
                    linkAttribute: { url in
                        return ("URL", url)
                    }
                ), textAlignment: .center)
                let subtitleText: NSAttributedString = nyxCard?.text ?? attributedText
                
                let textConstrainedSize = CGSize(width: giftSize.width - 32.0, height: CGFloat.greatestFiniteMagnitude)
                let (subtitleLayout, subtitleApply) = makeSubtitleLayout(TextNodeLayoutArguments(attributedString: subtitleText, backgroundColor: nil, maximumNumberOfLines: 0, truncationType: .end, constrainedSize: textConstrainedSize, alignment: .center, cutout: nil, insets: UIEdgeInsets()))
           
                giftSize.height = titleLayout.size.height + subtitleLayout.size.height + (nyxCard != nil ? 139.0 : 162.0)
                
                let backgroundSize = CGSize(width: giftSize.width, height: giftSize.height + 4.0)
                
                return (backgroundSize.width, { [weak self] boundingWidth in
                    return (backgroundSize, { [weak self] animation, synchronousLoads, info in
                        if let strongSelf = self {
                            strongSelf.item = item
                                                              
                            let imageFrame = CGRect(origin: CGPoint(x: floorToScreenPixels((boundingWidth - giftSize.width) / 2.0), y: 0.0), size: giftSize)
                            let mediaBackgroundFrame = imageFrame.insetBy(dx: -2.0, dy: -2.0)
                                                    
                            strongSelf.updateVisibility()
                            
                            let _ = titleApply()
                            let _ = subtitleApply(TextNodeWithEntities.Arguments(
                                context: item.context,
                                cache: item.controllerInteraction.presentationContext.animationCache,
                                renderer: item.controllerInteraction.presentationContext.animationRenderer,
                                placeholderColor: item.presentationData.theme.theme.chat.message.freeform.withWallpaper.reactionInactiveBackground,
                                attemptSynchronous: synchronousLoads
                            ))
                            
                                                        
                            let textFrame = CGRect(origin: CGPoint(x: mediaBackgroundFrame.minX + floorToScreenPixels((mediaBackgroundFrame.width - subtitleLayout.size.width) / 2.0), y: mediaBackgroundFrame.minY + 126.0), size: subtitleLayout.size)
                            strongSelf.subtitleNode.textNode.frame = textFrame
                            
                            let titleFrame = CGRect(origin: CGPoint(x: mediaBackgroundFrame.minX + floorToScreenPixels((mediaBackgroundFrame.width - titleLayout.size.width) / 2.0) , y: textFrame.maxY + 23.0), size: titleLayout.size)
                            strongSelf.titleNode.frame = titleFrame
                            
                            if strongSelf.mediaBackgroundContent == nil, let backgroundContent = item.controllerInteraction.presentationContext.backgroundNode?.makeBubbleBackground(for: .free) {
                                backgroundContent.clipsToBounds = true
                                backgroundContent.cornerRadius = 24.0
                                
                                strongSelf.mediaBackgroundContent = backgroundContent
                                strongSelf.insertSubnode(backgroundContent, at: 0)
                            }
                            
                            if let backgroundContent = strongSelf.mediaBackgroundContent {
                                animation.animator.updateFrame(layer: backgroundContent.layer, frame: mediaBackgroundFrame, completion: nil)
                                backgroundContent.clipsToBounds = true
                                
                                if hasActionButtons {
                                    backgroundContent.cornerRadius = 0.0
                                    if backgroundContent.view.mask == nil {
                                        backgroundContent.view.mask = UIImageView(image: generateImage(mediaBackgroundFrame.size, rotatedContext: { size, context in
                                            context.clear(CGRect(origin: .zero, size: size))
                                            context.setFillColor(UIColor.white.cgColor)
                                            
                                            context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.5), cornerWidth: 24.0, cornerHeight: 24.0, transform: nil))
                                            context.addPath(CGPath(roundedRect: CGRect(x: 0, y: size.height * 0.5 - 30.0, width: size.width, height: size.height * 0.5 + 30.0), cornerWidth: 8.0, cornerHeight: 8.0, transform: nil))
                                            context.fillPath()
                                        }))
                                    }
                                } else {
                                    backgroundContent.view.mask = nil
                                    backgroundContent.cornerRadius = 24.0
                                }
                            }
                            
                            // NyxGram offer card: the backdrop, clipped to the card's shape, and the ribbon
                            if let nyxCard {
                                CATransaction.begin()
                                CATransaction.setDisableActions(true)
                                strongSelf.nyxCardLayer.isHidden = false
                                strongSelf.nyxCardLayer.colors = [nyxCard.inner.cgColor, nyxCard.outer.cgColor]
                                strongSelf.nyxCardLayer.frame = mediaBackgroundFrame
                                strongSelf.nyxCardMask.frame = CGRect(origin: .zero, size: mediaBackgroundFrame.size)
                                let size = mediaBackgroundFrame.size
                                // Android CardBackground: the gradient's middle at min(50, h/2), radius lerp(min, max, .35) / 2
                                let gradientRadius = (min(size.width, size.height) + (max(size.width, size.height) - min(size.width, size.height)) * 0.35) / 2.0
                                let gradientCenterY = min(50.0, size.height / 2.0)
                                strongSelf.nyxCardLayer.startPoint = CGPoint(x: 0.5, y: gradientCenterY / size.height)
                                strongSelf.nyxCardLayer.endPoint = CGPoint(x: 0.5 + gradientRadius / size.width, y: (gradientCenterY + gradientRadius) / size.height)
                                strongSelf.nyxCardLayer.locations = [0.0, 1.0]
                                // the gift's pattern around the card's middle, in the backdrop's pattern color
                                strongSelf.nyxPatternContainer.frame = CGRect(origin: .zero, size: size)
                                if let patternFile = nyxCard.patternFile {
                                    let key = (patternFile.fileId.id, nyxCard.pattern.rgb)
                                    if strongSelf.nyxPatternKey?.0 != key.0 || strongSelf.nyxPatternKey?.1 != key.1 {
                                        strongSelf.nyxPatternKey = key
                                        for layer in strongSelf.nyxPatternLayers {
                                            layer.removeFromSuperlayer()
                                        }
                                        strongSelf.nyxPatternLayers = nyxOfferPatternLocations.map { location in
                                            let layer = InlineStickerItemLayer(
                                                context: .account(item.context),
                                                userLocation: .other,
                                                attemptSynchronousLoad: synchronousLoads,
                                                emoji: ChatTextInputTextCustomEmojiAttribute(interactivelySelectedFromPackId: nil, fileId: patternFile.fileId.id, file: patternFile),
                                                file: patternFile,
                                                cache: item.controllerInteraction.presentationContext.animationCache,
                                                renderer: item.controllerInteraction.presentationContext.animationRenderer,
                                                placeholderColor: .clear,
                                                pointSize: CGSize(width: location.2, height: location.2),
                                                dynamicColor: nyxCard.pattern,
                                                loopCount: 0
                                            )
                                            layer.opacity = Float(location.3)
                                            strongSelf.nyxPatternContainer.addSublayer(layer)
                                            return layer
                                        }
                                    }
                                    for (i, layer) in strongSelf.nyxPatternLayers.enumerated() {
                                        let location = nyxOfferPatternLocations[i]
                                        layer.frame = CGRect(x: size.width / 2.0 + location.0 - location.2 / 2.0, y: size.height / 2.0 + location.1 - location.2 / 2.0, width: location.2, height: location.2)
                                        layer.isVisibleForAnimations = false
                                    }
                                } else {
                                    strongSelf.nyxPatternKey = nil
                                    for layer in strongSelf.nyxPatternLayers {
                                        layer.removeFromSuperlayer()
                                    }
                                    strongSelf.nyxPatternLayers = []
                                }
                                if hasActionButtons {
                                    let path = CGMutablePath()
                                    path.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.5), cornerWidth: 24.0, cornerHeight: 24.0, transform: nil))
                                    path.addPath(CGPath(roundedRect: CGRect(x: 0, y: size.height * 0.5 - 30.0, width: size.width, height: size.height * 0.5 + 30.0), cornerWidth: 8.0, cornerHeight: 8.0, transform: nil))
                                    strongSelf.nyxCardMask.path = path
                                } else {
                                    strongSelf.nyxCardMask.path = CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: 24.0, cornerHeight: 24.0, transform: nil)
                                }
                                if strongSelf.nyxRibbonClip.superview == nil {
                                    strongSelf.view.addSubview(strongSelf.nyxRibbonClip)
                                }
                                strongSelf.nyxRibbonClip.isHidden = false
                                strongSelf.nyxRibbonClip.frame = mediaBackgroundFrame
                                var h: CGFloat = 0.0, sat: CGFloat = 0.0, b: CGFloat = 0.0, a: CGFloat = 0.0
                                nyxCard.outer.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
                                strongSelf.nyxRibbonView.backgroundColor = UIColor(hue: h, saturation: min(1.0, sat * 1.15), brightness: b * 0.75, alpha: 1.0)
                                let ribbonSize = CGSize(width: 92.0, height: 18.0)
                                strongSelf.nyxRibbonView.transform = .identity
                                strongSelf.nyxRibbonView.bounds = CGRect(origin: .zero, size: ribbonSize)
                                strongSelf.nyxRibbonLabel.frame = CGRect(origin: .zero, size: ribbonSize)
                                strongSelf.nyxRibbonView.center = CGPoint(x: mediaBackgroundFrame.width - 22.0, y: 22.0)
                                strongSelf.nyxRibbonView.transform = CGAffineTransform(rotationAngle: .pi / 4.0)
                                CATransaction.commit()
                                strongSelf.mediaBackgroundContent?.isHidden = true
                            } else {
                                strongSelf.nyxCardLayer.isHidden = true
                                strongSelf.nyxRibbonClip.isHidden = true
                                strongSelf.mediaBackgroundContent?.isHidden = false
                            }
                            
                            if let uniqueGift {
                                let iconSize = CGSize(width: 94.0, height: 94.0)
                                let _ = strongSelf.giftIcon.update(
                                    transition: .immediate,
                                    component: AnyComponent(GiftItemComponent(
                                        context: item.context,
                                        theme: item.presentationData.theme.theme,
                                        strings: item.presentationData.strings,
                                        peer: nil,
                                        subject: .uniqueGift(gift: uniqueGift, price: nil),
                                        mode: .thumbnail
                                    )),
                                    environment: {},
                                    containerSize: iconSize
                                )
                                if let giftIconView = strongSelf.giftIcon.view {
                                    if giftIconView.superview == nil {
                                        strongSelf.view.addSubview(giftIconView)
                                    }
                                    giftIconView.frame = CGRect(origin: CGPoint(x: mediaBackgroundFrame.minX + floorToScreenPixels((mediaBackgroundFrame.width - iconSize.width) / 2.0), y: mediaBackgroundFrame.minY + 17.0), size: iconSize)
                                }
                            }
                            
                            if let (rect, size) = strongSelf.absoluteRect {
                                strongSelf.updateAbsoluteRect(rect, within: size)
                            }
                             
                            switch strongSelf.visibility {
                            case .none:
                                strongSelf.subtitleNode.visibilityRect = nil
                            case let .visible(_, subRect):
                                var subRect = subRect
                                subRect.origin.x = 0.0
                                subRect.size.width = 10000.0
                                strongSelf.subtitleNode.visibilityRect = subRect
                            }
                        }
                    })
                })
            })
        }
    }

    override public func updateAbsoluteRect(_ rect: CGRect, within containerSize: CGSize) {
        self.absoluteRect = (rect, containerSize)
        
    }

    override public func unreadMessageRangeUpdated() {
        self.updateVisibility()
    }
    
    override public func tapActionAtPoint(_ point: CGPoint, gesture: TapLongTapOrDoubleTapGesture, isEstimating: Bool) -> ChatMessageBubbleContentTapAction {
        if self.mediaBackgroundContent?.frame.contains(point) == true || (!self.nyxCardLayer.isHidden && self.nyxCardLayer.frame.contains(point)) {
            return ChatMessageBubbleContentTapAction(content: .openMessage)
        } else {
            return ChatMessageBubbleContentTapAction(content: .none)
        }
    }
    
    private func updateVisibility() {
    }
}
