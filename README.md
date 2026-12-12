# SelectMenu

OpenMW mod that lets you activate tiny objects and items that are hard to put the crosshair on.

Map the **Activate Key** in the mod settings. Then:

- If you're looking at something you could normally activate, pressing the key activates it, exactly as if you'd pressed the vanilla Activate button.
- If you're **not**, the game pauses (configurable) and you enter *selection mode*. The thing closest to your crosshair is picked first, and the camera swings to it. Move left/right to cycle through objects, and forward/back to cycle through living actors. Press the Activate Key again to activate whatever is selected.
- Opening any UI window (inventory, journal, etc.) cancels selection mode.
- If nothing is in range, you'll hear a cancel sound.

If you have the [(OpenMW) UI Toolkit](https://www.nexusmods.com/morrowind/mods/60303) installed, the selected object gets the normal tooltip popup. Otherwise you'll see a simple name box.

## Installing

Requires OpenMW 0.49 or newer. Extract to your `mods/` folder. In your `openmw.cfg` file, add these lines in the correct spots:

```ini
data="/wherevermymodsare/mods/SelectMenu"
content=SelectMenu.omwscripts
```

## Configuration

Assign a key to **Activate Key** in the mod settings. Unbind that key from the vanilla Activate action first, otherwise pressing it while looking at an object will activate twice.

## Credits

Based on the target selection code from [ErnOneStick](https://github.com/erinpentecost/ErnOneStick) and the target detection from [ErnHUDHider](https://github.com/erinpentecost/ErnHUDHider).

### Sounds

- Wind 1 Loop by jasoneweber -- https://freesound.org/s/179110/ -- License: Attribution 3.0
- ping.mp3 by jolup123 -- https://freesound.org/s/668790/ -- License: Creative Commons 0
- Breath In by mooncubedesign -- https://freesound.org/s/319247/ -- License: Creative Commons 0
- cancel.wav by pierrecartoons1979 -- https://freesound.org/s/90119/ -- License: Attribution NonCommercial 3.0
