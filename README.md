# Mijia Pet Drinking Fountain (MMGG WI11) — SmartThings Edge Driver

A SmartThings Edge driver for the Xiaomi/MMGG pet drinking fountain (`mmgg.pet_waterer.wi11`), controlled **entirely over your local network** with the MIoT protocol.

Unlike the other drivers in this collection, this one was **written from the MIoT specification**, not adapted from an existing driver. No upstream Edge driver exists for this model.

| | Without this driver | With this driver |
|---|---|---|
| In SmartThings at all | **no** | yes |
| Where control happens | Xiaomi's cloud, via the Xiaomi Home app | **your LAN, UDP port 54321** |
| Works if your internet is down | no | **yes** |
| Dry-tank alert | app notification only | **a SmartThings event you can automate on** |
| Consumable tracking | in the app | filter, cotton and cleaning life, with reset commands |

## The problem this solves

The fountain is a Wi-Fi device with no Matter and no Zigbee, so SmartThings cannot see it. Everything goes through Xiaomi's cloud, which means the one thing you actually want — *tell me the moment the cats' water runs out* — lives in an app you are not looking at.

The device does answer on the local network over MIoT. Give the driver the device's **IP address** and its **token** and the dry-tank flag becomes an ordinary SmartThings event: a push notification, a light that turns red, a message to whoever is home.

It also exposes `noWaterTime`, which counts how many minutes the fountain has been dry. That is the difference between "the water ran out just now" and "the water ran out while we were away yesterday".

### What it does not do

**It does not measure how much your cats drink.** The MIoT specification for this model has no consumption counter — only the flags and the maintenance timers below. If you came here looking for per-cat intake data, this device cannot provide it and neither can this driver.

## Supported device

```
Xiaomi model : mmgg.pet_waterer.wi11
spec model   : mmgg-wi11
MIoT URN     : urn:miot-spec-v2:device:pet-drinking-fountain:0000A067:mmgg-wi11:1
Protocol     : MIoT over miIO transport, UDP/54321, AES-128-CBC
```

**Check the model id before installing.** MMGG ships at least twelve fountains under this family — `s1`, `s2`, `s3`, `s4`, `wi1`, `wc2`, `mgwil1`, `mgwil2` and others — with different property maps. Two ways to read yours without opening anything:

- The Xiaomi Cloud Tokens Extractor prints the model next to the token.
- Your router usually shows it in the DHCP hostname. Ours reported `mmgg-pet_waterer-wi11_miapE481`.

If yours is not `mmgg.pet_waterer.wi11`, this driver is the wrong one.

## Installation

1. Accept the channel invitation with the Samsung account that owns your hub:

   <https://bestow-regional.api.smartthings.com/invite/QG2o0wPxEl67>

2. Enroll your hub in the channel.
3. Under the enrolled hub, open **Available Drivers** and install *Mijia Pet Drinking Fountain (MMGG WI11)*.
4. Get the device's IP and token with [Xiaomi Cloud Tokens Extractor](https://github.com/PiotrMachowski/Xiaomi-cloud-tokens-extractor). Pick the same Xiaomi server region your Xiaomi Home app uses.
5. In the SmartThings app: **Add device → Scan nearby**. The driver creates one LAN device.
6. Open the new device's settings and fill in **IP Address** and **Token**.
7. Reserve the fountain's IP in your router's DHCP. If the address changes the driver goes quiet without reporting an error.

### Building it yourself instead

```
smartthings edge:drivers:package .
smartthings edge:channels:assign <driver-id> --channel <your-channel-id>
smartthings edge:drivers:install <driver-id> --hub <your-hub-id> --channel <your-channel-id>
```

## Settings

| Preference | What it does |
|---|---|
| `IP Address` | The fountain's address on your LAN. Reserve it in DHCP. |
| `Token` | The 32-character Xiaomi device token. Treat it like a password. |
| `Polling interval (seconds)` | How often the driver reads the device state. 30–300, default 60. |
| `Create another device` | Creates a second device of the same model. Leave off unless you have two. |

## What it exposes

| Feature | Access | MIoT | SmartThings |
|---|---:|---|---|
| Power | RW | `siid 2` / `piid 1` | `switch` |
| Fault | R | `siid 2` / `piid 2` | `petFountainFault` — noFaults / fault |
| Mode | RW | `siid 2` / `piid 3` | `petFountainMode` — `common` is the app's Standard (continuous), `smart` is its Smart mode (10 min on, 10 min off) |
| Filter life | R | `siid 3` / `piid 1` | `filterState.filterLifeRemaining` |
| Reset filter | Action | `siid 3` / `aiid 1` | `filterState.resetFilter` |
| Indicator light | RW | `siid 4` / `piid 1` | `petFountainIndicatorLight` |
| Cotton life | R | `siid 5` / `piid 1` | `petFountainCottonLife` — days |
| Reset cotton | Action | `siid 5` / `aiid 1` | `petFountainCottonLife.resetCotton` |
| Cleaning due in | R | `siid 6` / `piid 1` | `petFountainCleanDue` — days |
| Reset cleaning | Action | `siid 6` / `aiid 1` | `petFountainCleanDue.resetClean` |
| **Water present** | R | `siid 7` / `piid 1` | `petFountainNoWater` — see the polarity note below |
| **Dry for** | R | `siid 7` / `piid 2` | `petFountainDryTime` — minutes, 0–10080 |
| Pump blocked | R | `siid 7` / `piid 3` | `petFountainPumpBlocked` |
| Lid open | R | `siid 7` / `piid 4` | `petFountainLidUp` |

### The water flag reads backwards from its name

The specification calls `siid 7 / piid 1` **`no-water-flag`**, which reads as "true means there is no water". The device does the opposite. Measured on 17 December 2026, with the tank full:

| Source | Reading |
|---|---|
| Xiaomi Home app | *Su yeterli* — water sufficient |
| `siid 7 / piid 1` | `true` |
| `siid 7 / piid 2` (dry time) | `0` minutes |

Two independent signals say there is water while the "no water" flag is true, so the flag is really **water present**. The capability keeps its id (`petFountainNoWater`, already published) but its presentation now reads `on` as *Water OK* and `off` as *NO WATER*.

**This polarity has only been observed with a full tank.** It has not yet been confirmed against an empty one. Before you build a notification on it, let the tank actually run dry once — or lift the pump clear of the water for a minute — and check that the flag flips to `off` and the dry-time starts counting. If it turns out the other way, invert the two labels in `presentations/petFountainNoWater.json` and republish; no driver code has to change.

The mode names come from the specification, which is terser than the device. The Xiaomi Home app calls `common` **Standard mod** and `smart` **Akıllı mod**, and describes the latter as running the pump for ten minutes and then pausing for ten. The presentations in this repository use those longer labels.

Deliberately not exposed: `siid 8` factory reset (nobody needs that one wired to an automation) and `siid 9` timezone and location.

### A note on the filter reading

The device reports filter life in **days remaining, 0–30**. SmartThings' standard `filterState` capability takes a **percentage**, so the driver converts: 30 days becomes 100 %, 15 days becomes 50 %. The underlying value is days; the percentage is presentation.

Verified against the device: with the Xiaomi Home app reporting 10 days of carbon/pre-filter left, this driver showed 33 %. Cotton life and cleaning due are left in days, in custom capabilities, because nothing standard fits them.

## Custom capabilities

The nine custom capabilities live in **this account's own namespace** (`valleyresearch51028.petFountain*`), not a third party's. That matters: a driver built on someone else's custom capabilities breaks if they revise or withdraw them.

Their definitions are in `capabilities/` and their presentations in `presentations/`, so the whole set can be recreated from this repository.

**Two things a custom capability needs, and the second is easy to forget.** The capability itself only declares the data. Until you also publish a *presentation* for it, the SmartThings app renders nothing at all — the device page shows only the standard capabilities and the custom ones are invisible, with no error anywhere. The profile additionally needs a `deviceConfig` block listing which capabilities appear on the dashboard, in the detail view and in automations.

**A profile edit does not reach a device that is already paired.** A device is
pinned to the profile version that existed when it was created. Repackaging the
driver builds a new profile, but the paired device stays on the old one and the
app keeps resolving the old layout — no error, no warning, nothing in the logs.
The driver has to move the device across itself, with `try_update_metadata`.

Two things about that call, both measured here rather than assumed:

- It is matched on the profile **name**. Asked to move a device to the name it
  is already on, the platform decides nothing changed and **returns success
  without doing anything**. The call logged OK across four driver restarts while
  the device sat on its original profile id. So a profile edit that must reach
  paired devices needs a new profile *name* (`…-v2`), not just new contents.
- It belongs in **both** `init` and `infoChanged`. Updating an installed driver
  does not restart it for an already-paired device: the hub sends `infoChanged`
  and `init` never fires again. Hooked to `init` alone, the migration would only
  run for devices paired after the change — never for the one that needs it.

**A naming trap.** SmartThings derives the capability id from the *display name*, not from whatever you call the file. Three of these came out different from the working names used while building them:

| Working name | Actual id |
|---|---|
| `petFountainLight` | `petFountainIndicatorLight` |
| `petFountainNoWaterTime` | `petFountainDryTime` |
| `petFountainCleanTime` | `petFountainCleanDue` |

## Network notes

The driver runs on the hub and sends UDP straight to the fountain, so **the two must be able to reach each other**. If your IoT devices sit on their own VLAN, the hub needs to be on that VLAN too, or inter-VLAN traffic to UDP/54321 must be allowed.

Xiaomi devices answer the MIoT handshake reliably only from their **own subnet**. Probing one from a different VLAN can return nothing while the device is perfectly healthy — ICMP gets through, the MIoT probe does not. Do not read that silence as "local control is disabled".

## Credits

- **Transport** (`src/miot.lua`) is an independent implementation of Xiaomi's miIO/MIoT local protocol — the hello handshake, the 32-byte binary header, and the token-derived AES-128-CBC payload. The protocol is public and documented by projects such as [python-miio](https://github.com/rytilahti/python-miio); none of their code is used here.
- **`src/md5.lua`** is the MD5 core from [pure_lua_SHA](https://github.com/Egor-Skriptunoff/pure_lua_SHA) by Egor-Skriptunoff, MIT-licensed. The MIT notice is kept in the file header.
- The **profile, the nine custom capabilities and `src/init.lua`** were written here from the published `mmgg.pet_waterer.wi11` MIoT specification. No upstream Edge driver exists for this model.

Thanks to [wonjj6768/smartthings-miot-edge-driver](https://github.com/wonjj6768/smartthings-miot-edge-driver), which first showed that Xiaomi MIoT devices can be driven locally from a SmartThings Edge driver.

## Licence

MIT — see [LICENSE](LICENSE). `src/md5.lua` is MIT-licensed upstream (pure_lua_SHA) and keeps its own header notice.

Provided as is, with no warranty. The device token grants full local control of your fountain — keep it as private as a password.
