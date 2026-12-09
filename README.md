# Godot ALS

Godot ALS is a GDScript port of [ALS-Refactored](https://github.com/Sixze/ALS-Refactored).

## Use the addon in your project

1. Copy `addons/godot_als/` into your project's `addons/` directory, preserving the folder name. Enable **Godot ALS** under **Project Settings → Plugins** to set up the movement collision layer. Configure player actions in **Project Settings → Input Map**.
2. Select **Jolt Physics** as the 3D physics engine and enable physics interpolation to match the playground settings.
3. Instance [player.tscn](addons/godot_als/player/player.tscn) above a floor with collision. The scene includes the animated character, input controller, overlay menu, and shoulder camera. For an NPC, place [bot.tscn](addons/godot_als/ai/bot.tscn) on a navigation mesh and choose its gait and overlay in the Inspector.

## Restore the playground controls

The addon includes an optional [Input Map template](addons/godot_als/input_map.cfg) with the playground’s keyboard, mouse, and controller bindings.

1. Close the Godot editor and open your project’s `project.godot` in a text editor.
2. Under the existing `[input]` heading, replace or add the action blocks you want from the template. For example, copy the whole `jump={...}` block to restore just Jump. To restore every ALS action, use all the template’s blocks and keep any other project actions. If your project has no `[input]` section, copy the template’s heading along with the blocks.
3. Save and reopen the project. You can further customize the bindings in **Project Settings → Input Map**.

## How overlays work

An overlay describes what the character is doing with its body while locomotion continues underneath. For example, a pistol can move between relaxed carry, ready, and aim while the legs keep the same strafe cycle. The addon includes Default, Rifle, one- and two-handed Pistol, Torch, Injured, Box, Bow, and Binoculars.

[ALSLocomotion](addons/godot_als/player/locomotion.gd) computes the stride phase, direction weights, crouch blend, and turn pose. The sampled overlay combines a standing or crouched base pose with motion sampled at that same stride phase. Aim pitch selects a pose and aim yaw turns the upper body. Some overlays also adjust the pelvis and legs before foot placement. After foot placement, the overlay applies the upper-body pose and, where needed, aligns the support hand to the prop.

To equip an overlay from your own inventory or interaction code, call `select_overlay()` on the character after it is ready.

```gdscript
func pick_up_box(character: ALSCharacter) -> void:
    character.select_overlay(ALSCharacter.Overlay.BOX)

func put_down_box(character: ALSCharacter) -> void:
    character.select_overlay(ALSCharacter.Overlay.DEFAULT)
```

### Add a selectable overlay

Use the closest shipped overlay as a template. The libraries have a track layout specific to their controller, so retarget custom clips to the ALS skeleton and fit them to that layout before wiring them in. [sampled_overlay.gd](addons/godot_als/player/sampled_overlay.gd) shows how standing, crouching, pitch, stride, and airborne samples are evaluated.

For a carry prop, append an entry to `ALSCharacter.Overlay` in [als_character.gd](addons/godot_als/player/als_character.gd). Add the mesh under `CarryOverlay/Prop` in [als_character.tscn](addons/godot_als/player/als_character.tscn). In [carry_overlay.gd](addons/godot_als/player/carry_overlay.gd), map the entry to its library in `select()`, choose its holding hand, set mesh visibility, and include it in `can_aim` if it has a raised pose. Add the entry and display name at matching positions in [overlay_menu.gd](addons/godot_als/player/overlay_menu.gd).

Rifles and pistols use the same pose and stride sampler. To fit a new model, edit the `Mount` tracks for its offset from the holding hand and the `Grip` tracks for the support hand relative to the prop. Check the fit while aiming, strafing, and swapping shoulders. [Rifle library](addons/godot_als/character/overlays/Rifle.res) · [Two-handed pistol library](addons/godot_als/character/overlays/PistolTwoHanded.res)

For the rifle, `Sight` stores the sight-line motion during an aimed stride. The directional `jump_*` and `fall_*` clips drive its airborne upper body. The rifle controller also sets the Ready hold time and releases the support hand during a mantle. [Rifle controller](addons/godot_als/player/rifle_overlay.gd)

## Credits

Based on **Advanced Locomotion System** and **ALS-Refactored**. Upstream attribution and license text are included in the [addon license](addons/godot_als/LICENSE.md).
