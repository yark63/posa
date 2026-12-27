import AppKit

/// Single code source of truth matching `DESIGN.md` ("La poche", colors and glass from "Le Galet").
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

        /// Front of a small pocket in the menu: solid, it hides the bottom of the files.
        public static let menuPocketFront = NSColor(name: nil) { appearance in
            appearance.isDark ? NSColor(red: 0.17, green: 0.19, blue: 0.23, alpha: 1) : NSColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 1)
        }

        /// White edge of the files in the pocket, like a print.
        public static let pocketCardEdge = NSColor(name: nil) { appearance in
            NSColor(white: 1, alpha: appearance.isDark ? 0.86 : 1)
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

        /// Dot of a waiting update, the only use of red as a signal.
        public static let updateBadge = NSColor.systemRed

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

        /// Quiet ground of the guide, so the grouped cards stand out.
        public static let prefsPaneBackground = NSColor(name: nil) { appearance in
            appearance.isDark
                ? .windowBackgroundColor
                : NSColor(srgbRed: 244.0 / 255.0, green: 245.0 / 255.0, blue: 248.0 / 255.0, alpha: 1.0)
        }

        /// Front of the pockets drawn in the guide: solid, it hides the bottom of the files.
        public static let guidePocket = NSColor(name: nil) { appearance in
            appearance.isDark
                ? NSColor(srgbRed: 52.0 / 255.0, green: 58.0 / 255.0, blue: 70.0 / 255.0, alpha: 1.0)
                : NSColor(white: 1.0, alpha: 1.0)
        }

        /// The strip of their back above it.
        public static let guidePocketBack = NSColor(name: nil) { appearance in
            NSColor(white: 1.0, alpha: appearance.isDark ? 0.12 : 0.6)
        }

        /// Ground behind the pocket of the settings, from top to bottom.
        public static let stageWashTop = NSColor(name: nil) { appearance in
            NSColor(srgbRed: 10.0 / 255.0, green: 102.0 / 255.0, blue: 1.0, alpha: appearance.isDark ? 0.18 : 0.11)
        }
        public static let stageWashBottom = NSColor(srgbRed: 10.0 / 255.0, green: 102.0 / 255.0, blue: 1.0, alpha: 0.04)

        /// Ground under the switches of the settings. Dark glass needs none.
        public static let switchTrack = NSColor(name: nil) { appearance in
            NSColor(white: 0, alpha: appearance.isDark ? 0 : 0.16)
        }

        /// Optical Cobalt gradient of the app icon (`#3B8CFF` -> `#0B4DD6`).
        public static let iconGradientTop = NSColor(srgbRed: 59.0 / 255.0, green: 140.0 / 255.0, blue: 1.0, alpha: 1.0)
        public static let iconGradientBottom = NSColor(srgbRed: 11.0 / 255.0, green: 77.0 / 255.0, blue: 214.0 / 255.0, alpha: 1.0)

        /// Grouped card surface of the guide.
        public static let prefsCardBackground = NSColor(name: nil) { appearance in
            if appearance.isDark {
                return NSColor(white: 1.0, alpha: 0.055)
            } else {
                return NSColor(white: 1.0, alpha: 0.88)
            }
        }

        /// Grouped card border & row divider of the guide.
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

        /// 1-line notch badge ("3 · 14,2 Mo") — SF Pro Rounded 11 pt Semibold with tabular digits.
        public static let textNotch = rounded(ofSize: 11.0, weight: .semibold, tabular: true)

        /// File names in list rows — crisp SF Pro Text 12 pt Medium.
        public static let textFileName = NSFont.systemFont(ofSize: 12.0, weight: .medium)

        /// Name under each round button of Settings — SF Pro Rounded 11 pt Semibold.
        public static let textSettingsTab = rounded(ofSize: 11.0, weight: .semibold, tabular: false)

        /// Headline of the guide — SF Pro Rounded 20 pt Semibold.
        public static let textGuideTitle = rounded(ofSize: 20.0, weight: .semibold, tabular: false)

        /// Verb under each pocket of the guide — SF Pro Rounded 15 pt Semibold.
        public static let textGuideStep = rounded(ofSize: 15.0, weight: .semibold, tabular: false)

        /// Section heading in Settings — SF Pro Rounded 13 pt Semibold.
        public static let textPrefsSection = rounded(ofSize: 13.0, weight: .semibold, tabular: false)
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
        // La poche: a glass pocket, the files stick out of it. Distances from the top of the whole footprint
        public static let floatingWidth: CGFloat = 196
        public static let floatingHeight: CGFloat = 206
        public static var floatingSquareSize: CGFloat { floatingWidth }
        public static let floatingCornerRadius: CGFloat = 30  // bottom of the pocket
        public static let pocketMouthRadius: CGFloat = 14     // top of its front
        public static let pocketFrontTop: CGFloat = 124
        public static var pocketFrontHeight: CGFloat { floatingHeight - pocketFrontTop }
        public static let pocketBackTop: CGFloat = 104        // 20 pt of the back show above the front
        public static let pocketBackHeight: CGFloat = 64      // the rest is hidden by the front
        public static let pocketBackRadius: CGFloat = 18
        public static let pocketMouth: CGFloat = 134          // comes under the pointer when the shelf opens
        public static let pocketLabelInset: CGFloat = 18
        public static let pocketButtonInset: CGFloat = 26     // center of the last button, from the right edge
        public static let pocketCardWidth: CGFloat = 116      // white edge included
        public static let pocketCardHeight: CGFloat = 130
        public static let pocketCardTop: CGFloat = 12
        public static let pocketCardRadius: CGFloat = 14
        public static let pocketCardEdge: CGFloat = 2
        public static let pocketDropHeight: CGFloat = 90      // the files fall in from there
        public static let lipActionChipSize: CGFloat = 24     // exact 1:1 Cobalt circle, same size as the close button
        public static let shakeGap: CGFloat = 40              // between the pointer and the pocket called by a shake, wider than the halo
        public static let magneticDropHalo: CGFloat = 24      // forgiving drop catch margin around the pocket

        public static let tilePageRadius: CGFloat = 5
        public static let closeButtonSize: CGFloat = 24       // drawn circle
        public static let closeButtonHitSize: CGFloat = 32    // clickable square around it, lights up as a whole
        public static let closeButtonGap: CGFloat = 0         // integrated inside the pocket (zero air gap)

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

        // Menu bar popover: 3 small pockets of 84 + 2 x 14 between them + 2 x 18 around = 316 pt
        public static let menuBarMarkHeight: CGFloat = 16
        public static let menuBarMarkFileOpacity: CGFloat = 0.5
        public static let updateBadgeSize: CGFloat = 6        // exact 1:1 circle
        public static let updateBadgeGap: CGFloat = 1.25      // clear ring between the dot and the icon
        public static let menuWidth: CGFloat = 316
        public static let menuCornerRadius: CGFloat = 28
        public static let menuPadding: CGFloat = 18
        public static let menuColumns: Int = 3
        public static let menuMaxShelves: Int = 6
        public static let menuColumnGap: CGFloat = 14
        public static let menuLineGap: CGFloat = 18
        public static let menuGap: CGFloat = 10
        public static let menuSectionGap: CGFloat = 20
        public static let menuRowOutset: CGFloat = 8          // rows and footer reach closer to the edge than the pockets
        public static let menuMainHeight: CGFloat = 54
        public static let menuSecondHeight: CGFloat = 44
        public static let menuRowHeight: CGFloat = 36
        public static let menuRowRadius: CGFloat = 11
        public static let menuRoundSize: CGFloat = 50         // exact 1:1 circle
        public static let menuBadgeSize: CGFloat = 18         // exact 1:1 circle

        // Small pocket of the menu
        public static let menuCellWidth: CGFloat = 84
        public static let menuCellHeight: CGFloat = 106
        public static let menuPocketFrontHeight: CGFloat = 50
        public static let menuPocketBackHeight: CGFloat = 40
        public static let menuPocketBackBottom: CGFloat = 22
        public static let menuPocketBackRadius: CGFloat = 12
        public static let menuPocketTopRadius: CGFloat = 9
        public static let menuPocketBottomRadius: CGFloat = 17
        public static let menuCardWidth: CGFloat = 50
        public static let menuCardHeight: CGFloat = 62
        public static let menuCardRadius: CGFloat = 8
        public static let menuCardEdge: CGFloat = 1.5
        public static let menuCardLift: CGFloat = 5

        // Menu of a shelf, behind the three dots
        public static let paletteWidth: CGFloat = 288
        public static let palettePadding: CGFloat = 12

        // Settings, "La vitrine"
        public static let settingsWidth: CGFloat = 520
        public static let settingsHeight: CGFloat = 660
        public static let settingsMargin: CGFloat = 14
        public static let settingsTabSize: CGFloat = 44       // exact 1:1 circle
        public static let settingsCloseSize: CGFloat = 26     // exact 1:1 circle
        public static let settingsRowHeight: CGFloat = 40
        public static let stageHeight: CGFloat = 190
        public static let stageBarHeight: CGFloat = 30
        public static let stagePocketWidth: CGFloat = 132
        public static let stagePocketHeight: CGFloat = 142
        public static let stageScreenScale: CGFloat = 0.72    // smaller on the page that draws the whole screen
        public static let stageDropletSize: CGFloat = 42      // exact 1:1 circle

        // Guide: the pocket at 55 %
        public static let guidePocketWidth: CGFloat = 108
        public static let guidePocketHeight: CGFloat = 114
        public static let guidePocketFrontHeight: CGFloat = 45
        public static let guideCardWidth: CGFloat = 60
        public static let guideCardHeight: CGFloat = 67
        public static let guideCardRadius: CGFloat = 8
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
