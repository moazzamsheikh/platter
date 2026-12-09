<div align="center">

# Platter

**A photoreal listening room that lives on your Mac desktop.**

Whatever you play in Spotify or Apple Music spins on a turntable in a warm, ray-traced room.
The lamp glows in the colours of the album. Your record shelf fills itself as you listen.

<img src="docs/images/hero.jpg" alt="Platter: a turntable, record shelf and lamp in a softly lit room, used as a Mac wallpaper" width="100%">

[**Download the DMG**](https://github.com/moazzamsheikh/platter/releases/latest) · free, open source, no account needed

</div>

---

## What it does

- **Your music, on a real turntable.** The cover of the album that's playing is printed on the record label and spins at 33⅓ rpm. When you press play, the tonearm lifts, swings over and lowers onto the record; it tracks inward as the song plays and goes back to its rest when you stop.
- **Drop the needle anywhere.** Drag the tonearm onto the record to jump to that point in the song, or lift it off to pause.
- **Zoom in on the deck.** Click the turntable (or the magnifier) for a close-up, with previous, play/pause and next right there. The same controls sit in the corner of the desktop.
- **Three rooms.** A warm *Studio*; a *Vintage Den* with green damask, a mahogany sideboard and an oil painting; and a *Garden Studio* with a steel window opening onto a garden, where butterflies drift in and land on the flowers, the lamp and the records.
- **Three turntables.** A modern walnut deck, a vintage teak deck with an S-shaped arm, and a suitcase player whose lid opens when the music starts and closes after a while of quiet.
- **Flowers and a bear.** Put sunflowers, tulips, lilies or roses in the vase. A plush bear sits by the turntable: its face follows the music (happy, chill, sleepy, excited…), it reacts when you poke it, and it can wear headphones, a beanie and scarf, a bow tie or sunglasses.
- **The room matches the music.** Platter finds the strongest colour on the cover and turns the lamp's light that colour, so the glow on the wall, the reflections and the shade all change with the song.
- **Day, golden hour and night.** Each is a separate render with its own light. Automatic follows the clock and cross-fades between them. The lamp switches on and off on its own, without changing the time of day.
- **A shelf that grows with you.** Every album you play is added to the shelf. Your favourites face outward, recent ones lie in a stack by the lamp, and the rest line up as spines. Click the shelf (or press ⌘R) to flip through your crate.
- **Customize it.** *Customize Room…* in the menu shows photos of every room, turntable, bouquet and outfit; pick one and it changes right away.
- **Light on your Mac.** It's a menu-bar app with no Dock icon. It only redraws while something moves, and it stops completely when the desktop is covered.

<table>
<tr>
<td><img src="docs/images/golden.jpg" alt="The room at golden hour"></td>
<td><img src="docs/images/day.jpg" alt="The room in daylight"></td>
</tr>
<tr>
<td align="center"><sub>Golden hour</sub></td>
<td align="center"><sub>Day</sub></td>
</tr>
</table>

### The lamp follows the album

<img src="docs/images/moods.jpg" alt="The same room with the lamp light in three colours taken from three album covers" width="100%">

<sub>The same room with three albums. The lamp light, its reflections and a faint wash over the room take the cover's main colour. Choose Vivid, Subtle or Off from the menu.</sub>

### Rooms

<table>
<tr>
<td><img src="docs/images/room_den.jpg" alt="The Vintage Den: green damask wallpaper, a mahogany sideboard and a vintage turntable"></td>
<td><img src="docs/images/room_garden.jpg" alt="The Garden Studio: a steel-framed window onto a garden, tulips outside, a suitcase record player and butterflies"></td>
</tr>
<tr>
<td align="center"><sub>Vintage Den</sub></td>
<td align="center"><sub>Garden Studio, with butterflies</sub></td>
</tr>
</table>

### Turntables, flowers and the bear

<img src="docs/images/companions.jpg" alt="Tulips in the vase, butterflies on the flowers and the turntable, and a happy plush bear wearing headphones" width="100%">

<sub>Tulips in the vase, a bear in headphones who's enjoying the song, and butterflies that came in from the garden.</sub>

### Dig through your crate

<img src="docs/images/crate.jpg" alt="The Record Shelf window: album sleeves standing in a crate in perspective, titles along their top edges" width="100%">

<sub>Every album you've played, in the order you choose. Scroll to flip through, and click the record in front to play it.</sub>

### Close up

<img src="docs/images/detail.jpg" alt="Close-up of the turntable with the album art on the label" width="100%">

## Install

1. Download `Platter.dmg` from the [latest release](https://github.com/moazzamsheikh/platter/releases/latest) and drag **Platter** into Applications.
2. The app isn't notarized by Apple, so the first time you open it, **right-click Platter › Open › Open**. Or run:
   ```sh
   xattr -dr com.apple.quarantine /Applications/Platter.app
   ```
3. When macOS asks *"Platter wants to control Spotify"* (or Music), click **OK**. This is how Platter reads the current track: no login and no API key.

Platter needs macOS 14 Sonoma or later, on Intel or Apple silicon.

## Build from source

```sh
git clone https://github.com/moazzamsheikh/platter.git
cd platter
./build.sh          # → build/Platter.app and build/Platter.dmg
UNIVERSAL=1 ./build.sh   # one app for Intel and Apple silicon
```

You only need the Xcode command-line tools (`xcode-select --install`); full Xcode isn't required.
`build.sh` downloads the pre-rendered room from the latest release if you haven't rendered your own.

## How it works

The room isn't a real-time 3D scene: it's a photograph rendered once in Blender Cycles. The trick is
making the parts that change (album covers, the label, the card, the lamp) look like they were in the photo all along.

```mermaid
flowchart LR
    A[Blender scene<br/>CC0 models &amp; textures] -->|Cycles| B[Image layers]
    B --> C[photo]
    B --> D[diffuse light on<br/>album surfaces]
    B --> E[reflections]
    B --> F[UV + slot id]
    B --> G[lamp-only light]
    H[Now playing +<br/>your library] --> I[Metal shader]
    C & D & E & F & G --> I
    I --> J[Desktop]
```

1. **Render** (`render/build_scene.py`). Every surface that shows album art is rendered white and tagged
   with its texture coordinates and a slot number. Separate layers are saved for the diffuse light that falls on those
   surfaces, the reflections on top of them, and the light that comes from the lamp alone.
2. **Composite** (`Sources/Platter/RoomPlate.swift`). For each pixel, a Metal shader looks up which album
   belongs there, multiplies its art by the rendered light, and adds the reflections back. It then sends the result through the
   same AgX colour transform Blender used, baked into a 3D LUT. Covers pick up the room's real shadows,
   falloff and gloss. The record label is rotated in texture space, so it spins.
3. **Recolour** (`Mood.swift`). The lamp's own light is scaled by a colour taken from the cover, and the
   change is applied as a difference against the original photo. With the mood off, you see exactly what Blender rendered.
4. **Now playing** (`NowPlaying.swift`). Platter asks Spotify or Music through AppleScript and listens for their
   playback notifications. Album art comes from the player, or from the iTunes Search API as a fallback.

| File | What it does |
| --- | --- |
| `RoomPlate.swift` | Loads the render layers, Metal shader, album-art atlas, hit-testing |
| `RoomWindow.swift` | Full-screen desktop window, which album goes where, hover and click, zoom, rooms |
| `Tonearm.swift` | The tonearm and lid in exact perspective: rigs from the camera matrix, motion, needle drops |
| `Companion.swift` | The bear's moods (from the song) and its hand-drawn faces |
| `Butterflies.swift` | Butterflies flying in the room's 3D space, projected through the camera |
| `Customize.swift` | The Customize Room window |
| `Mood.swift` | Picks the cover's accent colour and turns it into lamp light |
| `NowPlaying.swift` | Spotify / Apple Music bridge, artwork, turntable spin physics |
| `Library.swift`, `ShelfBrowser.swift` | The album shelf and song history (saved in `~/Library/Application Support/Platter`) |
| `CrateView.swift` | The record crate you flip through |
| `TurntableView.swift` | A compact SwiftUI turntable widget (Scene › Widget) |
| `render/` | Blender scene (`build_scene.py`), rooms (`rooms.py`), turntables, flowers and the bear (`turntables.py`, `props.py`), render scripts and packer |

## Make your own room

Everything in the room is generated from code and free assets, so you can change it.

```sh
cd render
python3 fetch_assets.py          # CC0 models, textures and HDRIs from Poly Haven (~250 MB)
./render_rooms.sh                # every room, light, turntable, bouquet and outfit, then packs them
cd .. && ./build.sh              # bundles render/out/rooms/*/packed into the app
```

The base image of each room is a 3584×2240 render; the turntables, arms, lids, flowers and bear are rendered
separately as small patches and cut-outs, so the app can swap them and move the tonearm in perspective.
All of it is a long night on a laptop CPU. Render one room or one light with `ROOMS=garden MODES=day`, or try a
quick low-res pass with `RES=960 SAMPLES=32 PATCH_SAMPLES=24`. Preview the result with sample albums
without launching the app:

```sh
PLATTER_ROOM_GARDEN=render/out/rooms/garden/packed ROOM=garden TURNTABLE=suitcase LID=102 \
    BUTTERFLIES=1 FLOWERS=tulip OUTFIT=beanie MOOD=vivid \
    .build/release/Platter --room-snapshot room.png golden
```

To add a room, write a `build_<name>()` in `render/rooms.py` that re-dresses the studio (walls, furniture,
light) without moving the cabinet top, so the turntables, props and tonearm geometry stay valid.

## FAQ

**Does it work with the Spotify free tier?** Yes. Platter only reads what the desktop app is playing.

**Does it collect anything?** No. Your shelf is a JSON file on your Mac. The only network request is the
iTunes Search API, which Platter calls when a player doesn't provide artwork.

**It covers my desktop icons.** That's what makes the room clickable. Turn off *Clickable Room* in the menu to
put it below your icons, as a view-only wallpaper.

**It asks for permission again after I rebuilt it.** Self-built apps are signed ad hoc, so macOS treats each
build as a new app. Click OK again.

## Credits

- 3D models, textures, the painting in the den and the HDRIs are from [Poly Haven](https://polyhaven.com), released under CC0.
- The turntables, flowers, bear, butterflies and the den's sideboard are modelled in code for Platter.
- Rendered with [Blender](https://www.blender.org) Cycles.
- Album covers in the screenshots are invented for this README.

Platter isn't affiliated with Spotify or Apple. Spotify and Apple Music are trademarks of their owners.

## License

[MIT](LICENSE)
