# ZLT P28 flash layout (20 MTD partitions)

NAND, ~125 MB total. SoC: Sanechips/ZTE ZX297520, linux 3.4.110, U-Boot 2011.09 (ZXIC).

Dumped read-only: small partitions via serial (`dd` of `/dev/mtdblockN` → gzip → base64 → PC, md5 checked both ends), big ones via TFTP over LAN. Every one verified device md5 == PC md5 except mtd16 (see note).

| mtd | name | bytes | md5 | notes |
|---|---|---|---|---|
| 0 | zloader | 524288 | `33d91bec11455f87beb1fbbce8667d9d` | primary bootloader, SoC sig `ZX7521V1` |
| 1 | uboot | 1048576 | `a0c30f0fa60252ad425d375e04fa3611` | U-Boot |
| 2 | cpurpm | 524288 | `b729257329216190f22014b5432f8634` | CPU runtime power mgmt |
| 3 | uboot-mirr | 1048576 | `a0c30f0fa60252ad425d375e04fa3611` | backup bootloader (same hash as mtd1) |
| 4 | nvfac | 1048576 | `44da6f6bc190a0d1df3b44c81d509c9f` | factory NV |
| 5 | nvro | 2097152 | `8aa747b01e5ae2aeb25e1743acf9800f` | read-only NV |
| 6 | **nvrw** | 3145728 | `a6b877afd19db3f3d0d81dc997d844f8` | **read-write NV, the lock lives here** |
| 7 | fotaflag | 1048576 | `2fdd6851b32ae931637d4845c037b550` | empty |
| 8 | cpuphy | 6815744 | `a1c791a9b588da33da51a74af6a64f1b` | |
| 9 | sms | 524288 | `38eb11b49b828dc070270680a8a37845` | sms storage |
| 10 | cpups | 8388608 | `cb383b6c06a9e5b2e8c4e568574a4f2d` | |
| 11 | cpuap | 5242880 | `57dfc30de342a7ae89579d6e1cd5e4e7` | |
| 12 | cpfs | 2097152 | `8bd5651f6ff19d80d66008f13edcf71f` | compressed fs |
| 13 | recovery | 1048576 | `2fdd6851b32ae931637d4845c037b550` | empty |
| 14 | recovery-kernel | 1048576 | `2fdd6851b32ae931637d4845c037b550` | empty |
| 15 | cdrom | 1048576 | `2fdd6851b32ae931637d4845c037b550` | empty |
| 16 | userdata | 70254592 | `cb2fb83a52afc968af09948bad8f615a` | rootfs (ubifs), mounted rw so live snapshot, valid UBI# image, 1546 files extracted offline |
| 17 | fotaupdate | 18874368 | `de3ac9cc78f9d2c430acf0503bcb1cd7` | |
| 18 | yaffs | 1048576 | `0079e1a5ab8538895d448c37ec40d1af` | jffs2, holds `apply_config.conf` (the staging copy, NOT the real config) |
| 19 | securefs | 4194304 | `48a186a2fa84e50b2f3fef5227523e23` | keys/certs (UBI#) |

## where the config actually is

- the live carrier config is managed by the `nv` tool and stored binary-packed in `/etc_rw/nv/main/cfg` (backup at `/etc_rw/nv/backup/cfg`). this is what the unlock edits.
- `/yaffs/apply_config.conf` (the `*_s` suffixed variables) is a secondary staging copy that the `tz_listen` daemon rewrites from the real config. editing it does nothing. this is the trap.

## empty-partition hash

`2fdd6851b32ae931637d4845c037b550` is just the md5 of an all-0xFF erased 1 MB block, so fotaflag / recovery / recovery-kernel / cdrom all share it. mtd1 and mtd3 sharing a hash is the uboot mirror being an exact copy.
