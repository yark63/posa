import AppKit

/// Single code source of truth matching `DESIGN.md` (Direction B: "Le Galet").
/// Any visual change is a design decision first, a value here second.
public enum Tokens {

    // MARK: - Colors

    public enum Color {
        /// Pure hardware notch black (`#0B0B0D`) for MacBook notch bar & external top-edge capsule.
        public static let surfaceNotch = NSColor(
            srgbRed: 11.0 / 255.0,
            green: 11.0 / 255.0,
            blue: 13.0 / 255.0,
            alpha: 1.0
        )

        /// Subtle translucent glass tint layered over `.hudWindow` for luminous Liquid Glass clarity.
        public static let glassWash = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(srgbRed: 42.0 / 255.0, green: 48.0 / 255.0, blue: 60.0 / 255.0, alpha: 0.24)
            } else {
                return NSColor(white: 1.0, alpha: 0.26)
            }
        }

        /// Crisp opaque backing behind non-photo front previews so rear stack cards never bleed through.
        public static let frontCardSurface = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(srgbRed: 44.0 / 255.0, green: 50.0 / 255.0, blue: 62.0 / 255.0, alpha: 1.0)
            } else {
                return NSColor(white: 0.99, alpha: 1.0)
            }
        }

        /// Thumbnail tile & rear stack card backing inside the floating pebble (light/dark adaptive).
        public static let surfaceTile = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.08)
            } else {
                return NSColor(white: 1.0, alpha: 0.68)
            }
        }

        /// Subtle tile / card border inside the detail gallery.
        public static let borderTile = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.14)
            } else {
                return NSColor(white: 0.0, alpha: 0.08)
            }
        }

        /// Smooth solid concentric optical glass ring for the empty pebble (no dashes).
        public static let emptyRingStroke = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.16)
            } else {
                return NSColor(white: 1.0, alpha: 0.66)
            }
        }

        /// Luminous inner wash for the empty glass pebble ring.
        public static let emptyRingFill = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.05)
            } else {
                return NSColor(white: 1.0, alpha: 0.22)
            }
        }

        /// 1 pt outer specular hairline on floating pebble, glass droplets & edge-docked droplet.
        public static let borderGlass = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.22)
            } else {
                return NSColor(white: 1.0, alpha: 0.84)
            }
        }

        /// Crisp card frame border around stacked previews.
        public static let stackCardBorder = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.28)
            } else {
                return NSColor(white: 1.0, alpha: 0.88)
            }
        }

        /// Rear Z-depth card 1 backing (paper-bright peek behind front preview).
        public static let stackRearCardPrimary = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 0.88, alpha: 0.88)
            } else {
                return NSColor(white: 0.99, alpha: 0.94)
            }
        }

        /// Rear Z-depth card 2 backing (cool glass peek behind card 1).
        public static let stackRearCardSecondary = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(srgbRed: 50.0 / 255.0, green: 68.0 / 255.0, blue: 94.0 / 255.0, alpha: 0.78)
            } else {
                return NSColor(srgbRed: 218.0 / 255.0, green: 232.0 / 255.0, blue: 250.0 / 255.0, alpha: 0.86)
            }
        }

        /// Subtle top-edge inner specular sheen on Liquid Glass surfaces.
        public static let glassTopHighlight = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.24)
            } else {
                return NSColor(white: 1.0, alpha: 0.94)
            }
        }

        /// Subtle bottom-edge inner catchlight on Liquid Glass surfaces.
        public static let glassBottomCatchlight = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.08)
            } else {
                return NSColor(white: 1.0, alpha: 0.42)
            }
        }

        /// Quiet bottom hairline on the pure-black notch bar so it reads cleanly against dark wallpapers.
        public static let notchHairline = NSColor(white: 1.0, alpha: 0.10)

        /// Fallback opaque surface when macOS Reduce Transparency is enabled.
        public static let surfaceReducedTransparency = NSColor.windowBackgroundColor

        /// Primary ink (item count, primary text, icon hover).
        public static let inkPrimary = NSColor.labelColor

        /// Secondary ink (total size, subtle metadata, resting icons) — guaranteed contrast on Liquid Glass.
        public static let inkSecondary = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.64)
            } else {
                return NSColor(white: 0.0, alpha: 0.58)
            }
        }

        /// Quiet frosted top handle grabber inside the pebble.
        public static let grabberPill = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.28)
            } else {
                return NSColor(white: 0.0, alpha: 0.20)
            }
        }

        /// Hover highlight for the top handle grabber.
        public static let grabberPillHover = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.52)
            } else {
                return NSColor(white: 0.0, alpha: 0.38)
            }
        }

        /// Soft card background inside Liquid Glass popovers (Palette Tactile & Top Menu Bar).
        public static let glassCardSurface = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.08)
            } else {
                return NSColor(white: 1.0, alpha: 0.58)
            }
        }

        /// Subtle border around nested cards inside Liquid Glass popovers.
        public static let glassCardBorder = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.13)
            } else {
                return NSColor(white: 1.0, alpha: 0.78)
            }
        }

        /// Destructive tint for Clear / Quit / Trash actions in Liquid Glass popovers.
        public static let destructiveInk = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(srgbRed: 248.0 / 255.0, green: 113.0 / 255.0, blue: 113.0 / 255.0, alpha: 1.0)
            } else {
                return NSColor(srgbRed: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0, alpha: 1.0)
            }
        }

        /// Quiet hint ink inside the empty pebble.
        public static let inkEmptyHint = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.56)
            } else {
                return NSColor(white: 0.0, alpha: 0.54)
            }
        }

        /// Subtle hover fill for monochrome circular icon buttons.
        public static let iconButtonHover = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.14)
            } else {
                return NSColor(white: 0.0, alpha: 0.07)
            }
        }

        /// Filled button with white text: the same cobalt in light and dark, dark enough for the text to stay readable.
        public static let actionFill = NSColor(srgbRed: 0x0A / 255, green: 0x5C / 255, blue: 0xF0 / 255, alpha: 1)

        /// Close button under the pointer: clearly darker than its resting circle.
        public static let closeButtonHover = NSColor(name: nil) { appearance in
            NSColor(white: appearance.isDark ? 1.0 : 0.0, alpha: appearance.isDark ? 0.30 : 0.18)
        }

        /// Optical Cobalt (`#0A66FF` light / `#409CFF` dark) — primary brand accent for Le Galet.
        public static let accentActive = NSColor(name: nil) { appearance in
            if appearance.isDark {
                // #409CFF
                return NSColor(srgbRed: 64.0 / 255.0, green: 156.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0)
            } else {
                // #0A66FF
                return NSColor(srgbRed: 10.0 / 255.0, green: 102.0 / 255.0, blue: 255.0 / 255.0, alpha: 1.0)
            }
        }

        /// Soft Optical Cobalt wash behind active circular chips, droplets & shortcut pills.
        public static let accentActiveSurface = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(srgbRed: 64.0 / 255.0, green: 156.0 / 255.0, blue: 255.0 / 255.0, alpha: 0.22)
            } else {
                return NSColor(srgbRed: 10.0 / 255.0, green: 102.0 / 255.0, blue: 255.0 / 255.0, alpha: 0.14)
            }
        }

        /// Fixed Optical Cobalt (`#409CFF`) for the pure-black 1-line notch bar.
        public static let accentNotchDot = NSColor(
            srgbRed: 64.0 / 255.0,
            green: 156.0 / 255.0,
            blue: 255.0 / 255.0,
            alpha: 1.0
        )

        /// Primary text inside the pure-black notch bar.
        public static let notchInkPrimary = NSColor(white: 0.96, alpha: 0.94)

        /// Subtle pill background inside the pure-black notch bar.
        public static let notchPillBackground = NSColor(white: 1.0, alpha: 0.13)

        /// Hairline around mini-thumbnails in the notch bar.
        public static let notchThumbBorder = NSColor(white: 1.0, alpha: 0.20)

        /// Optical Cobalt vertical grip pill on the edge-docked glass droplet.
        public static let edgeTabGrip = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(srgbRed: 64.0 / 255.0, green: 156.0 / 255.0, blue: 255.0 / 255.0, alpha: 0.88)
            } else {
                return NSColor(srgbRed: 10.0 / 255.0, green: 102.0 / 255.0, blue: 255.0 / 255.0, alpha: 0.78)
            }
        }

        /// Quiet ground of Settings and the guide, so the grouped cards stand out.
        public static let prefsPaneBackground = NSColor(name: nil) { appearance in
            appearance.isDark
                ? .windowBackgroundColor
                : NSColor(srgbRed: 244.0 / 255.0, green: 245.0 / 255.0, blue: 248.0 / 255.0, alpha: 1.0)
        }

        /// Body of the pebbles drawn in the guide.
        public static let guidePebble = NSColor(name: nil) { appearance in
            appearance.isDark
                ? NSColor(srgbRed: 52.0 / 255.0, green: 58.0 / 255.0, blue: 70.0 / 255.0, alpha: 1.0)
                : NSColor(white: 1.0, alpha: 0.86)
        }

        /// Optical Cobalt gradient of the app icon (`#3B8CFF` -> `#0B4DD6`).
        public static let iconGradientTop = NSColor(srgbRed: 59.0 / 255.0, green: 140.0 / 255.0, blue: 1.0, alpha: 1.0)
        public static let iconGradientBottom = NSColor(srgbRed: 11.0 / 255.0, green: 77.0 / 255.0, blue: 214.0 / 255.0, alpha: 1.0)

        /// Grouped card surface in modern macOS sidebar Settings.
        public static let prefsCardBackground = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.055)
            } else {
                return NSColor(white: 1.0, alpha: 0.88)
            }
        }

        /// Grouped card border & row divider in Settings.
        public static let prefsCardBorder = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.10)
            } else {
                return NSColor(white: 0.0, alpha: 0.08)
            }
        }
    }

    // MARK: - Materials

    public enum Material {
        public static let surfaceGlass: NSVisualEffectView.Material = .popover
        public static let edgeTabGlass: NSVisualEffectView.Material = .popover
        public static let prefsSidebar: NSVisualEffectView.Material = .sidebar
    }

    // MARK: - Typography

    @MainActor
    public enum Typography {
        /// Native SF Pro Rounded helper (optional tabular digits for zero-jitter counters).
        public static func rounded(ofSize size: CGFloat, weight: NSFont.Weight, tabular: Bool = false) -> NSFont {
            let base = tabular
                ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight)
            if let descriptor = base.fontDescriptor.withDesign(.rounded),
               let font = NSFont(descriptor: descriptor, size: size) {
                return font
            }
            return base
        }

        /// Shelf item count ("3 éléments") — SF Pro Rounded 12 pt Semibold with tabular digits.
        public static let textCount = rounded(ofSize: 12.0, weight: .semibold, tabular: true)

        /// Total size ("14,2 Mo") & metadata — SF Pro Rounded 10.5 pt Regular with tabular digits.
        public static let textMeta = rounded(ofSize: 10.5, weight: .regular, tabular: true)

        /// Quiet empty-pebble hint ("Déposer ici") — SF Pro Rounded 11.5 pt Medium.
        public static let textEmptyHint = rounded(ofSize: 11.5, weight: .medium, tabular: false)

        /// 1-line notch badge ("3 · 14,2 Mo") — SF Pro Rounded 11 pt Semibold with tabular digits.
        public static let textNotch = rounded(ofSize: 11.0, weight: .semibold, tabular: true)

        /// File names in list rows — crisp SF Pro Text 12 pt Medium.
        public static let textFileName = NSFont.systemFont(ofSize: 12.0, weight: .medium)

        /// Page title in modern sidebar Settings — SF Pro Rounded 17 pt Semibold.
        public static let textPrefsTitle = rounded(ofSize: 17.0, weight: .semibold, tabular: false)

        /// Headline of the guide — SF Pro Rounded 20 pt Semibold.
        public static let textGuideTitle = rounded(ofSize: 20.0, weight: .semibold, tabular: false)

        /// Verb under each pebble of the guide — SF Pro Rounded 15 pt Semibold.
        public static let textGuideStep = rounded(ofSize: 15.0, weight: .semibold, tabular: false)

        /// Section heading in Settings — SF Pro Rounded 12.5 pt Semibold.
        public static let textPrefsSection = rounded(ofSize: 12.5, weight: .semibold, tabular: false)
    }

    // MARK: - Spacing & Geometry

    public enum Spacing {
        public static let xxs: CGFloat = 4
        public static let xs: CGFloat = 6
        public static let sm: CGFloat = 8
        public static let md: CGFloat = 10
        public static let lg: CGFloat = 12
        public static let xl: CGFloat = 16
    }

    public enum Layout {
        // Le Galet: 4:5 vertical refractive glass pebble with top grab handle + integrated close ×
        public static let floatingWidth: CGFloat = 164
        public static let floatingHeight: CGFloat = 206
        /// Backward-compatible alias equal to pebble width.
        public static var floatingSquareSize: CGFloat { floatingWidth }
        public static let floatingCornerRadius: CGFloat = 32
        public static let floatingPadding: CGFloat = 10
        public static let emptyRingCornerRadius: CGFloat = 22 // exact concentric: 32 - 10
        public static let frontPreviewRadius: CGFloat = 22    // exact concentric: 32 - 10
        public static let handleBarHeight: CGFloat = 34
        public static let grabberWidth: CGFloat = 34
        public static let grabberHeight: CGFloat = 4
        public static let stackRearPrimaryRadius: CGFloat = 18
        public static let stackRearSecondaryRadius: CGFloat = 14
        public static let pebbleLipHeight: CGFloat = 42
        public static let lipActionChipSize: CGFloat = 24     // exact 1:1 Cobalt circle inside pebble lip
        public static let magneticDropHalo: CGFloat = 24      // forgiving drop catch margin around pebble

        /// Preview fitting box inside the upper pebble frame (for non-photo document pages).
        public static let stackPreviewBox = CGSize(width: 144, height: 124)
        public static let stackPictureRadius: CGFloat = 22
        public static let stackPageRadius: CGFloat = 12
        public static let tilePageRadius: CGFloat = 5
        public static let closeButtonSize: CGFloat = 20       // drawn circle, right edge on the preview's
        public static let closeButtonHitSize: CGFloat = 32    // clickable square around it, lights up as a whole
        public static let closeButtonCenter: CGFloat = 20     // from the top and the right; the grabber shares this line
        public static let closeButtonGap: CGFloat = 0         // integrated inside the pebble (zero air gap)

        // Liquid Glass Detail Gallery: card size follows the item count (see `ShelfDetailLayout`)
        public static let tileSide: CGFloat = 64
        public static let detailHeaderHeight: CGFloat = 24
        public static let detailHeaderGap: CGFloat = 10
        public static let detailCornerRadius: CGFloat = 26
        public static let detailPadding: CGFloat = 12
        public static let tileCornerRadius: CGFloat = 14      // exact concentric: 26 - 12
        public static let gridGap: CGFloat = 6
        public static let listRowHeight: CGFloat = 34
        public static let listRowWidth: CGFloat = 276
        public static let listGap: CGFloat = 2
        public static let listThumbSize: CGFloat = 26

        // Curved Glass Droplets (both Quick Actions & Drag Instant Actions): 4 × 34 + 3 × 7 = 157 pt
        public static let dropletSize: CGFloat = 34           // exact 1:1 true circle
        public static let dropletGap: CGFloat = 7
        public static let dropletArcLift: CGFloat = 2.5       // subtle organic curve on inner droplets
        public static let instantTargetSize: CGFloat = 34
        public static let instantTargetGap: CGFloat = 7
        public static let quickActionGap: CGFloat = 8
        public static let quickActionPillHeight: CGFloat = 34 // preserves placement math for droplets below
        public static let edgeSnapDistance: CGFloat = 14
        public static let shelfTintOpacity: CGFloat = 0.14

        // Menu bar popover: three actions, then the shelves on the same three columns, 3 x 96 + 2 x 8 + 2 x 12 = 328 pt
        public static let menuBarMarkHeight: CGFloat = 16
        public static let menuBarMarkFileOpacity: CGFloat = 0.5
        public static let menuWidth: CGFloat = 328
        public static let menuCornerRadius: CGFloat = 28
        public static let menuPadding: CGFloat = 12
        public static let menuGap: CGFloat = 8
        public static let menuColumns: Int = 3
        public static let menuMaxShelves: Int = 6
        public static let menuCellWidth: CGFloat = 96
        public static let menuCellHeight: CGFloat = 120       // exact 4:5, like the pebble
        public static let menuCellRadius: CGFloat = 16        // exact concentric: 28 - 12
        public static let menuLipHeight: CGFloat = 36         // name and detail, straight on the glass
        public static let menuSectionGap: CGFloat = 14
        public static let menuActionHeight: CGFloat = 72
        public static let menuBadgeSize: CGFloat = 18         // exact 1:1 circle

        // Guide: the pebble at 58 %, same 4:5 shape
        public static let guidePebbleWidth: CGFloat = 96
        public static let guidePebbleHeight: CGFloat = 120
        public static let guidePebbleRadius: CGFloat = 20
        public static let guidePebblePadding: CGFloat = 6
        public static let guidePreviewRadius: CGFloat = 14    // exact concentric: 20 - 6
        public static let guideBandRadius: CGFloat = 20

        // 1-Line Notch Shelf
        public static let notchHeight: CGFloat = 36
        public static let notchBottomCornerRadius: CGFloat = 15
        public static let notchMiniThumbSize: CGFloat = 22
        public static let notchMiniThumbRadius: CGFloat = 6
        public static let notchMaxVisibleThumbs: Int = 3
        public static let notchDotSize: CGFloat = 6
        public static let notchTriggerStripHeight: CGFloat = 4

        // Edge-Docked Glass Droplet
        public static let edgeTabWidth: CGFloat = 13
        public static let edgeTabHeight: CGFloat = 58
        public static let edgeTabCornerRadius: CGFloat = 12
        public static let edgeTabGripWidth: CGFloat = 3
        public static let edgeTabGripHeight: CGFloat = 20
    }

    // MARK: - Shelf Tints

    /// Native system colors, so they follow light, dark and high-contrast modes.
    public static func shelfTint(_ color: ShelfColor) -> NSColor {
        switch color {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .teal: return .systemTeal
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        }
    }

    // MARK: - Motion

    public enum Motion {
        /// Movement principle: "comme une goutte de verre sur une lentille : départ vif, atterrissage fluide."
        /// Authored curve: cubic-bezier(0.16, 1, 0.3, 1) — fast start, silky settle, zero bounce.
        public static func timingFunction() -> CAMediaTimingFunction {
            CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
        }

        /// Critically-damped GPU spring for 120 Hz ProMotion tactile feedback (zero bounce, silky settle).
        public static func spring(
            keyPath: String,
            stiffness: CGFloat = 340,
            damping: CGFloat = 30,
            mass: CGFloat = 1.0
        ) -> CASpringAnimation {
            let anim = CASpringAnimation(keyPath: keyPath)
            anim.stiffness = stiffness
            anim.damping = damping
            anim.mass = mass
            anim.initialVelocity = 0
            anim.duration = anim.settlingDuration
            return anim
        }

        /// Fast tactile response (hover, press, drag lift): 120 ms.
        public static let responseDuration: TimeInterval = 0.12
        /// Arrival / expansion transition (open shelf, droplets bloom, detail morph, notch expand): 200 ms.
        public static let duration: TimeInterval = 0.20
        /// Departure transition (close shelf, collapse droplets): 130 ms (leaving is faster than arriving).
        public static let exitDuration: TimeInterval = 0.13

        public static let floatingInitialScale: CGFloat = 0.94
        public static let dragHoverScale: CGFloat = 1.035

        @MainActor
        public static var reduceMotion: Bool {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }

        @MainActor
        public static var effectiveDuration: TimeInterval {
            reduceMotion ? 0.0 : duration
        }

        @MainActor
        public static var effectiveResponseDuration: TimeInterval {
            reduceMotion ? 0.0 : responseDuration
        }

        @MainActor
        public static var effectiveExitDuration: TimeInterval {
            reduceMotion ? 0.0 : exitDuration
        }
    }
}

public extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
