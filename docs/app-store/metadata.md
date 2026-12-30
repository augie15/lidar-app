# App Store Connect metadata

Paste these into App Store Connect. Character counts are exact (counted by script).

## App name (30 characters max)

"Tilda" alone is probably taken. Names are checked for uniqueness only when you save them in App Store Connect, so try them in order.

| Option | Name | Characters |
|---|---|---|
| 1 | `Tilda: LiDAR 3D Scanner` | 23 |
| 2 (**in use**: the App Store Connect record was created with this name) | `Tilda: Room & Object Scanner` | 28 |
| 3 | `Tilda LiDAR Room Scanner` | 24 |

## Subtitle (30 characters max)

`LiDAR floor plans & 3D models` (29 characters)

Written for the name in use, "Tilda: Room & Object Scanner". It avoids repeating words from the name or keywords, because Apple indexes all three together, and adds "LiDAR" and "3D", which the name no longer has. "Free" moved to the keywords.

## Promotional text (170 characters max)

```
New: better scans of unfinished rooms. Tilda finds framed walls, beams and bulkheads, and measures ceilings to open joists. PLY export is fixed too.
```
(148 characters, for 1.2). This field can be changed at any time without a new review.

## Description (4000 characters max)

(3152 characters)

```
Tilda turns the LiDAR scanner in your iPhone Pro into a fast, private 3D scanner. Scan a room, a whole floor or an object, then export in a few taps. Free, with no accounts, no ads and no tracking.

ROOM SCANS
- Scan one room, or switch to whole-floor mode and merge several rooms into one model.
- Get a clean 3D model with walls, doors, windows and furniture, plus a floor plan.
- Room summary with square footage, ceiling height, and door and window counts. Share it as a PDF.
- Photo tour: swipe through photos pinned to spots on the floor plan.
- Walk-through: move through your scanned space in 3D.
- Scanning tips remind you to tilt up and down and change height, so nothing is missed.

3D PHOTOS
- Turn a scan into a photo-real 3D scene you can look around: a Gaussian splat, trained right on your iPhone in minutes.
- A quick photo check tells you how sharp it will be before you start.
- Blurry photos are skipped and people walking through are masked out, using Apple's on-device Vision.
- Look around with orbit, pan and zoom, or share the file to other splat viewers.

OBJECT SCANS
- Photoreal: a textured 3D model built on your iPhone with Apple's Object Capture.
- LiDAR quick: an instant shape that works well for shiny or plain objects.

MESH SCANS
- Mesh: solid surfaces colored from the camera.
- Point cloud: millions of colored LiDAR points.
- Surfaces: walls, floor, furniture and more in separate colors.

EXPORT ANYWHERE
- USDZ, OBJ, STL and PLY for Blender, CAD, 3D printing and AR.
- Photos with camera poses for photogrammetry and Gaussian splat tools.
- Photos for Mac, to rebuild an object at full detail with Object Capture.
- Share by AirDrop, Files, Mail or any app. Scans also show up in the Files app.

APPLE INTELLIGENCE (OPTIONAL)
- Tilda names and summarizes your scans and suggests tags. Tell it what you scan for (renovation, real estate, interior design or home inventory) and the summary follows.
- Ask a scan questions such as "How much paint for the walls?" or "Will a 2 m sofa fit?"
- Finds HVAC vents, bathroom fans and baseboard heaters in room scans and marks them on the floor plan, ready for you to check.
- It all runs on your iPhone with Apple's on-device model. Nothing is sent to a cloud.

SIRI, SHORTCUTS AND SPOTLIGHT
- Say "Start a room scan in Tilda" or "Open my latest scan in Tilda".
- Find your scans in Spotlight search.

FREE AND PRIVATE
- No account, no ads, no analytics. Every feature is free.
- Scans stay on your iPhone. Tilda makes no network connections of its own.
- Data leaves your phone only when you choose to export or share a file.

REQUIREMENTS
- An iPhone with a LiDAR scanner (Pro models, iPhone 12 Pro and later) running iOS 18 or later. Without LiDAR, Tilda explains that scanning is not available.
- 3D photos need an iPhone 15 Pro or later Pro model.
- Apple Intelligence features need iOS 26 or later on a supported iPhone with Apple Intelligence turned on. Finding fixtures from photos needs iOS 27.

Tips: walk slowly, keep walls, floor and corners in view, and use the flash in dark rooms.

Questions or ideas? Visit the support page or send feedback from Settings.
```

## Keywords (100 characters max)

```
measure,square footage,sqft,usdz,obj,stl,ply,point cloud,mesh,photogrammetry,roomplan,splat,free
```
(96 characters. 1.1 swaps "home" for "splat".)

Rules followed: comma-separated, no spaces after commas, none of the words from the name in use (tilda, room, object, scanner) or the subtitle (lidar, floor, plans, 3d, models).

## Categories

- Primary: **Utilities**. Alternative: **Graphics & Design**.
- Secondary: **Productivity**. Alternative: **Business**.

Reasoning: Tilda is a capture and measurement tool, and Utilities has less crowding than Graphics & Design. Graphics & Design suits the 3D export angle but pits it against creative suites. Pick one primary and one secondary in App Store Connect.

## URLs

| Field | URL |
|---|---|
| Support URL | https://augie15.github.io/lidar-app/support.html |
| Marketing URL | https://augie15.github.io/lidar-app/ |
| Privacy Policy URL | https://augie15.github.io/lidar-app/privacy.html |

These work after GitHub Pages is enabled (Settings, Pages, Deploy from branch, main, /docs).

## Contact information (App Review and support)

brett@augiesrentals.ca. This email is also published on the support and privacy pages.

## Copyright

`2026 Brett Auger` (App Store Connect adds the symbol itself, so do not type one. Replace with your legal name or company if different.)

## Other fields

- Version: 1.2 (build number is bumped by `scripts/archive.sh --bump`). 1.0 (build 2) was approved on 2026-11-25. 1.1 went live on 2026-12-24.
- Price: Free. Tilda Premium is on hold (see below).
- What's New (v1.2, 377 characters):

```
- Unfinished rooms: Tilda now looks for framed walls with no drywall yet, and shows them on the floor plan and in the 3D preview.
- Beams and bulkheads: dropped beams, soffits and duct runs are found and added to the plan and the 3D model.
- Ceiling height: measured to the underside of open joists, not the subfloor above them.
- PLY export now works. It didn't before. Sorry.
```

- What's New (v1.0): `First release.`
- What's New (v1.1, 578 characters):

```
- 3D photos: turn a scan into a photo-real Gaussian splat, trained on your iPhone (iPhone 15 Pro or later). A quick check tells you how sharp it will be before you start.
- Scanning tips: gentle reminders to tilt up and down, change height and slow down, so your scans capture more.
- Fixtures: more reliable vent, bathroom fan and baseboard heater finding, and a new check using the 3D photo.
- Insights: tell Tilda what you scan for (renovation, real estate, interior design or home inventory) and summaries follow it.
- Now runs on iOS 18 and later.
- Fixes and improvements.
```

## In-app purchase: Tilda Premium

**On hold (2026-12-30).** Apple requires a GST/HST number from Canadian sellers, and there isn't one yet. The purchase exists in App Store Connect as a draft. The code is compiled out: uncomment the two `PREMIUM` lines in `project.yml` to bring it back, then restore the text below, the purchase line in `docs/privacy.html` and the purchase row in `app-privacy.md` (both are in commit 541cd16).

Description section:

```
TILDA PREMIUM (YOU DO NOT NEED IT)
- What you get: a gold app icon and a blue background.
- What else you get: nothing. Seriously, that's it.
- It's a one-time purchase that supports development. Every scanning feature stays free, whether you buy it or not.
```

What's New line: `- Tilda Premium: pay once, get a gold icon and a blue background. That's all of it. Every feature stays free, and buying it supports development.`

Review notes section:

```
IN-APP PURCHASE
Tilda Premium (com.augie15.tilda.premium, non-consumable) is cosmetic: a gold app icon and a blue background, nothing else. No feature is locked behind it. Find it at Settings (gear, top right), Support Tilda, Tilda Premium; Restore purchase is on the same screen. After buying, both can be switched on or off there.
```

| Field | Value |
|---|---|
| Type | Non-Consumable |
| Reference name | `Tilda Premium` |
| Product ID | `com.augie15.tilda.premium` (must match `PremiumStore.productID`; can never be reused) |
| Price | $4.99 |
| Display name (30 max) | `Tilda Premium` |
| Description (45 max) | `A gold icon and a blue background. That's it.` |
| Family Sharing | Off |
| Review screenshot | `docs/app-store/screenshots/premium-review.png` |

Don't call it a donation anywhere: guideline 3.2.1 keeps in-app fundraising for approved nonprofits. "Supports development" is fine.

Before it can be sold: Paid Apps agreement, bank and tax details in App Store Connect, Business. The first in-app purchase must be submitted together with an app version. The App Store Small Business Program (separate enrolment) lowers Apple's share from 30% to 15%.

## Other listing files

- Age rating: see `age-rating.md`. Privacy: see `app-privacy.md`.
