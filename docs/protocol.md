# Samsung SL-C48x scan protocol

The scanner listens on raw TCP port 9400 and announces itself with Bonjour as `_scanner._tcp`. It speaks the same Samsung/Xerox MFP command set as the SANE `xerox_mfp` backend. This document comes from a log of a scan session and from test scans.

## Commands

Each command is 4 bytes: `1b a8 <code> 00`. Each reply is 32 bytes and starts with `a8 <status> 1d`. A status of `00` means OK.

| Code | Name | Reply |
| --- | --- | --- |
| `12` | Inquiry | 70 bytes: model name from byte 4, max width and height (1/1200 in) at bytes 41 and 45. |
| `16` | Reserve unit | 32 bytes. Just after a scan, the status can be `02` for a while. Ask again. |
| `24` | Set window | 25-byte command, see below. |
| `31` | Object position (start the scan) | 32 bytes. |
| `28` | Read status | 32 bytes, see below. |
| `29` | Read image | Exactly the number of bytes that the last status gave. |
| `06` | Abort | 32 bytes. Send it after each scan. |
| `17` | Release unit | 32 bytes. |

## Set window

```
1b a8 24 13 30  WW WW WW WW  HH HH HH HH  RR RR  XI XH  YI YH  CM 06 02 02 40 00
```

- `W`, `H`: window size in 1/1200 inch, big-endian 32-bit.
- `R`: resolution code, two times. 0 = 75, 2 = 150, 5 = 300, 7 = 600, 8 = 1200, 9 = 200, 10 = 100 dpi. 0, 5, 7 and 8 are verified.
- `XI XH`, `YI YH`: the offset as whole inches and hundredths of an inch. 5.48 in is `05 30`.
- `CM`: colour mode. `05` is 24-bit RGB (verified). `03` is 8-bit grey (verified).
- `40`: the flatbed.

## Data loop

1. Send read status (`28`). If byte 1 is not `00`, or bit `0x80` of byte 3 is clear, wait and ask again. Byte 1 is `08` while the lamp warms up.
2. Bytes 4–7 give the block length, bytes 8–9 the lines in the block, bytes 10–11 the pixels in each line.
3. Send read image (`29`) and read exactly the block length.
4. In colour mode each block is a separate JPEG strip of 32 lines. Stack the strips from top to bottom.
5. Bit `0x01` of byte 3 marks the last block.

After the last block, send abort (`06`) and release unit (`17`).

## White frame

The scanner paints a white frame of about 2 mm (85–100 units of 1/1200 inch) along each edge of a window. The image content stays in its true position and scale. The frame comes at each resolution. Thus the app asks for a window that is 180 units bigger on each side than the area that it keeps.
