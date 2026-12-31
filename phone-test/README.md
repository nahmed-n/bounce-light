# Phone test

A small game that measures what BounceLight costs on a real phone. **Results from phones are very welcome**, because the numbers in the docs come from one laptop.

It compares 100 and 25 glowing objects with the glow off and on, and the bounced light on its own. It also tries 100 objects that all face different ways, and bounced lights that reach 60, 48 and 36 studs. It takes about two and a half minutes.

## Running it

1. Download [`BounceLightPhoneTest.rbxlx`](BounceLightPhoneTest.rbxlx) and open it in Roblox Studio.
2. Choose **File > Publish to Roblox As** and create a **new** game. It can stay private.
3. In **Experience Settings > Security**, turn on **Allow Mesh / Image APIs** and save. The [translucency guide](../docs/TRANSLUCENCY.md#1-turn-on-one-setting) explains this setting.
4. Open the game on your phone, signed in to the same account.
5. Tap **Start test** and leave the phone alone until it says **Finished**.

Then [open an issue](https://github.com/nahmed-n/bounce-light/issues) with a screenshot and your phone's model.

## Reading the results

| Column | Meaning |
|---|---|
| FPS | Average frame rate. Phones often stop at 60, so also check the next two |
| slow | 99 out of 100 frames were faster than this, in milliseconds |
| GPU | Typical graphics time per frame in milliseconds; a dash if the phone doesn't report it |
| GPU95 | 95 out of 100 frames took less graphics time than this |
| draws | Draw calls. Each glowing object needs its own |
| MB | Memory the game was using |

Some rows need a word of explanation:

- **100 turned** has the same objects as **100 glowing**, each turned a different way.
- **Range 60, 48 and 36** use their own lights, exactly 24 studs apart. Compare them with each other, not with **Bounced light**, whose lights are 20 studs apart. Shorter ranges are made brighter, as BounceLight itself does. 36 is what it uses at this spacing.
- **Below about 30 FPS**, some glow images may still be loading while the glowing rows are measured, which can make them look slower.

The first six rows measure the same things as earlier versions of this test, so they can be compared. An earlier version was checked in Studio, including on a simulated phone, but there are no results from real phones here yet.

After changing the scripts, run `python phone-test/update.py` to put them into the place file.
