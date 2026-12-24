# unlocking a dialog ZLT P28 over serial

notes from carrier-unlocking my own 4G router. uart access, a full firmware dump, and finding out the lock wasn't living where everyone said it was.

> heads up: this is my own hardware, done for learning and because i wanted to put a different sim in a router i paid for. nothing here is a "unlock any router" service. if you try this on your own box you can brick it, so back everything up first like i did.

---

## why i even bothered

i've got a ZLT P28. it's the little white 4G CPE Dialog hands out for home broadband here in sri lanka. decent hardware honestly, cat4 LTE, external antenna ports, the works. one problem: it's locked to Dialog. drop any other sim in it and the web UI just sulks at you with "invalid sim card".

i wanted to run a Mobitel sim in it. that's it. that was the whole mission. so i figured, how hard can it be.

turns out the answer is "harder than it should've been, but mostly because of a fake usb chip, not the router".

the router itself is a Sanechips/ZTE ZX297520 running linux 3.4.110 with the usual ML100+ LTE module inside. same family as the ZTE MF910 / ZLT P21 stuff, so there was already breadcrumbs on XDA to follow.

## the plan

nothing fancy:

1. get a shell on it
2. back up literally everything before touching anything
3. find where the carrier lock actually lives
4. flip it
5. profit (put my sim in)

steps 1 to 4 went fine. step 5 is where i'm currently stuck, and i'll be honest about that at the bottom instead of pretending it all worked.

## step 1: serial, and the fake chip that ate two days

the P28 has a UART on the board. 3v3 logic, 115200 8N1, standard stuff. i soldered on a CH340 usb to ttl adapter, wired it up, opened the port and...

`Error 31 (device not functioning)`

every single time i tried to set the port to 115200. the adapter showed up fine in device manager, drivers "working properly", but the second anything tried to actually configure the baud rate it died. SetCommState, `mode`, plink, putty, didn't matter. all of them hit the same wall.

spent way too long assuming it was my wiring or my code. it wasn't.

the CH340 i had is a **counterfeit chip**. and the current official WCH windows driver (3.9.2024.9) has anti-clone logic baked in. if it decides your chip is a clone it quietly refuses to configure it. so the driver was "working", it just wasn't going to let a fake chip do anything useful.

the fix was to roll the driver back to an older one from before they added that check:

- removed the 3.9.2024.9 package (`oem25.inf`)
- installed the old **3.5.2019.1** driver (`oem72.inf`), which is still WHQL signed so windows accepts it
- then blocked windows update from silently shoving 3.9 back on and re-breaking everything mid session:
  - `DriverSearching\SearchOrderConfig = 0`
  - `WindowsUpdate\ExcludeWUDriversInQualityUpdate = 1`

soon as the old driver was in, 115200 configured first try and the shell came up. two days of "my code is broken" and it was a driver being too clever. lesson learned, buy genuine FTDI next time.

## step 2: getting root (anticlimactic)

so about that shell. you open the serial console and it just... drops you to root.

```
~ #  id
uid=0(admin) gid=0(root)
```

no login, no password, straight to uid 0. which, you know, is a whole separate conversation about CPE security, but very convenient for me today.

## step 3: back up everything first (the boring important part)

before changing a single byte i wanted a full image of the flash. if i'm going to mess with carrier locking i want to be able to put it back exactly how it was.

the P28 has 20 mtd partitions, about 125 MB of NAND all in. i pulled every one of them. the full table with sizes and md5s is in [`docs/partition-map.md`](docs/partition-map.md).

two methods depending on size:

**small partitions over serial.** `dd` the mtdblock, pipe through gzip, base64 it, and read it off the console. then decode on the PC and check the md5 against the on-device `md5sum`. slow but reliable for the little ones (bootloaders, the NV stores, securefs).

there was one annoying catch. the router runs a watchdog that prints `[check_dnsmasq] dnsmasq count=N` to the **same** serial console i'm reading my base64 off of. so every so often it would inject a line of garbage right into the middle of my transfer and corrupt it. fix was just to md5 every dump and automatically re-pull any that didn't match. also quieted the console during dumps with:

```sh
echo 0 0 0 0 > /proc/sys/kernel/printk
```

**big partitions over LAN.** the rootfs (userdata) alone is 67 MB. doing that over 115200 serial would take hours and almost certainly get corrupted. so i wrote a tiny TFTP server in powershell ([`tools/tftp_recv.ps1`](tools/tftp_recv.ps1)), joined the router's wifi, and had it push the big mtdblocks straight to my laptop:

```sh
tftp -p -b 1428 -l /dev/mtdblock16 <laptop-ip>
```

about 100 Mbps instead of a trickle. all 20 partitions verified except the rootfs, and that one's expected, the thing is mounted read-write and changing under me while i read it, so a live raw image can never match a later md5. it's still a structurally valid UBI image, i pulled 1546 files out of it offline to confirm.

(the other script in here, [`tools/serial_relay.ps1`](tools/serial_relay.ps1), is the little win32 serial bridge i used to drive the console from automation instead of babysitting putty. it's handy on its own.)

## step 4: where the lock ACTUALLY lives

this is the bit that cost me the most head scratching, and it's the reason i'm writing this up.

every guide, including my own first notes, points you at a file called `/yaffs/apply_config.conf`. it's full of promising looking stuff:

```sh
tz_lock_plmn_state_s="yes"
tz_lock_plmn_list_s="41311,41317,41302"   # 413 = sri lanka, these are Dialog's codes
unlock_plmn_psk="sztz@8358#"
tr069_app_enable_s="1"
```

so naturally i `sed`'d those to "no", rebooted, felt clever.

nothing changed.

turns out `apply_config.conf` is a red herring. notice the `_s` suffix on everything. that file is a **secondary / staging copy**. there's a daemon called `tz_listen` that treats the real config as the source of truth and just rewrites apply_config.conf from it. so editing the conf file does genuinely nothing, it gets stomped.

the real config is managed by a cli tool called `nv`:

```sh
nv get tz_lock_plmn_state
nv set tz_lock_plmn_state=no
nv save
```

and it's stored binary-packed in `/etc_rw/nv/main/cfg`. that's the actual lock. the web export you can pull from the UI is just a decoded view of this. once i was looking at `nv` instead of the conf file, everything made sense.

the lock itself isn't a baseband NCK hardlock either. `tz_lock_sim=0`, the modem isn't SIM-locked at the radio level. it's a **userspace dial-guard**: a connection manager that checks your sim's PLMN against that allowed list and refuses to bring the link up if you're not Dialog. the PSK above is a factory key embedded in the binaries (`goahead`, `tz_listen`), already documented on XDA, not a secret i'm leaking.

## flipping it

so, the actual change, via `nv` not the conf file:

```sh
nv set tz_lock_plmn_state=no      # kill the PLMN dial-guard
nv set tz_lock_band_state=no      # don't restrict bands either
nv set plmn_unlock=1
nv set tr069_app_enable=0         # stop the ISP auto-config plane re-locking it remotely
nv save
reboot
```

that `tr069_app_enable=0` matters. TR-069 is how the ISP pushes remote config. if you leave it on, Dialog's ACS can just quietly re-lock you later. turning it off means my changes actually stay mine.

after reboot i checked `/etc_rw/nv/main/cfg` and `tz_lock_plmn_state` was still `no`. persisted. the net select mode had also flipped from "Only_LTE" to auto on its own.

## did it actually work?

the lock part, yes. and this is the satisfying bit.

dropped the Mobitel sim in, and instead of "invalid sim card" it came up `+CPIN: READY`. the modem read it as a normal sim. `CIMI` gave me a Mobitel IMSI (413 01 ...), so it's talking to the sim fine.

then i ran an operator scan straight at the modem:

```
AT+COPS=?
+COPS: (1,"","","41311",7,0),(3,"DIALOG","DIALOG","41302",7,0)
```

that's the dial-guard being gone. the modem is now doing **normal** operator selection based on the sim. it marks Dialog (41302) as *forbidden*, which is exactly right for a Mobitel sim, and lists the other network as available. before the unlock it wouldn't even entertain a non-Dialog sim. so the guard is genuinely off and the radio is making its own decisions again.

## the part i'm still stuck on (being honest)

here's where i am right now: **the unlock works but the thing won't camp on a cell.**

```
AT+CFUN?   -> 1        (radio is on)
AT+CGATT?  -> 0        (not attached)
AT+CESQ    -> 99,99,255,255,255,255   (basically no signal)
AT+CSQ     -> 0,99
AT+CEER    -> "No suitable cells in routing area"
```

so the software is fine, there's just no RF getting in. and before you say "well your unlock corrupted an RF setting", that was my first thought too. so i went and diffed every band and RF nv variable against my pre-unlock backup. result: the only three things that changed are the three i changed on purpose. the band lists are byte-identical to stock, and the auto band list decodes to B1/2/3/5/7/8/28/38/39/40/41, which covers all of Mobitel's bands. nothing's corrupted.

which points at hardware. both the internal antennas and the external ports on this thing feed the ML100+ module through tiny u.FL pigtail connectors, and i had the board apart for the UART work. my strong suspicion is i knocked one (or both) of those u.FL connectors loose during the teardown. even "no antenna" should normally pick up *something* if the pigtails are seated, and i'm getting a flat 255 across the board, which screams disconnected feed.

so next time i've got the case open: reseat the u.FL connectors, then re-check `CESQ` and let it try to register. the hard part (the actual unlock) is done. this is just a soldering-iron-and-tweezers problem now.

will update when it camps.

## what's in here

```
.
├── README.md              <- you're reading it
├── docs/
│   └── partition-map.md    <- all 20 mtd partitions, sizes, md5s, what each one is
└── tools/
    ├── serial_relay.ps1    <- win32 serial bridge, drive the console from scripts
    └── tftp_recv.ps1       <- tiny tftp server for pulling big mtd images over LAN
```

what's deliberately NOT in here: the firmware binaries themselves (they're ZTE's, and they carry my device's identity, IMEI and keys), and anything with my credentials in it. those stay on my disk.

## stuff that helped

- the XDA threads on the ZTE MF910 / ZLT P21 family, same SoC and NV layout
- the `nv` tool itself, `nv show` dumps the whole config once you know to look there instead of the conf file

---

*my own device, documented for learning. do what you want with the scripts.*
