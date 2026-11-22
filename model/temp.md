# sending 0x12(?)
  t state  pc instruction             x osr# dly tx
  0 STALL   0 pull side 1 [7]         0   32   0  1
  1 STALL   0 pull side 1 [7]         0   32   0  1
  2 STALL   0 pull side 1 [7]         0   32   0  1
  3 EXEC    0 pull side 1 [7]         0    0   7  1
  4 DELAY   1   (holding)             0    0   6  1
  5 DELAY   1   (holding)             0    0   5  1
  6 DELAY   1   (holding)             0    0   4  1
  7 DELAY   1   (holding)             0    0   3  1
  8 DELAY   1   (holding)             0    0   2  1
  9 DELAY   1   (holding)             0    0   1  1
 10 DELAY   1   (holding)             0    0   0  1
 11 EXEC    1 set x, 7 side 0 [7]     7    0   7  0
 12 DELAY   2   (holding)             7    0   6  0
 13 DELAY   2   (holding)             7    0   5  0
 14 DELAY   2   (holding)             7    0   4  0
 15 DELAY   2   (holding)             7    0   3  0
 16 DELAY   2   (holding)             7    0   2  0
 17 DELAY   2   (holding)             7    0   1  0
 18 DELAY   2   (holding)             7    0   0  0
 19 EXEC    2 out pins, 1             7    1   0  0
 20 EXEC    3 jmp x-- bitloop [6]     6    1   6  0
 21 DELAY   2   (holding)             6    1   5  0
 22 DELAY   2   (holding)             6    1   4  0
 23 DELAY   2   (holding)             6    1   3  0
 24 DELAY   2   (holding)             6    1   2  0
 25 DELAY   2   (holding)             6    1   1  0
 26 DELAY   2   (holding)             6    1   0  0
 27 EXEC    2 out pins, 1             6    2   0  1
 28 EXEC    3 jmp x-- bitloop [6]     5    2   6  1
 29 DELAY   2   (holding)             5    2   5  1
 30 DELAY   2   (holding)             5    2   4  1
 31 DELAY   2   (holding)             5    2   3  1
 32 DELAY   2   (holding)             5    2   2  1
 33 DELAY   2   (holding)             5    2   1  1
 34 DELAY   2   (holding)             5    2   0  1
 35 EXEC    2 out pins, 1             5    3   0  0
 36 EXEC    3 jmp x-- bitloop [6]     4    3   6  0
 37 DELAY   2   (holding)             4    3   5  0
 38 DELAY   2   (holding)             4    3   4  0
 39 DELAY   2   (holding)             4    3   3  0
 40 DELAY   2   (holding)             4    3   2  0
 41 DELAY   2   (holding)             4    3   1  0
 42 DELAY   2   (holding)             4    3   0  0
 43 EXEC    2 out pins, 1             4    4   0  0
 44 EXEC    3 jmp x-- bitloop [6]     3    4   6  0
 45 DELAY   2   (holding)             3    4   5  0
 46 DELAY   2   (holding)             3    4   4  0
 47 DELAY   2   (holding)             3    4   3  0
 48 DELAY   2   (holding)             3    4   2  0
 49 DELAY   2   (holding)             3    4   1  0
 50 DELAY   2   (holding)             3    4   0  0
 51 EXEC    2 out pins, 1             3    5   0  1
 52 EXEC    3 jmp x-- bitloop [6]     2    5   6  1
 53 DELAY   2   (holding)             2    5   5  1
 54 DELAY   2   (holding)             2    5   4  1
 55 DELAY   2   (holding)             2    5   3  1
 56 DELAY   2   (holding)             2    5   2  1
 57 DELAY   2   (holding)             2    5   1  1
 58 DELAY   2   (holding)             2    5   0  1
 59 EXEC    2 out pins, 1             2    6   0  0
 60 EXEC    3 jmp x-- bitloop [6]     1    6   6  0
 61 DELAY   2   (holding)             1    6   5  0
 62 DELAY   2   (holding)             1    6   4  0
 63 DELAY   2   (holding)             1    6   3  0
 64 DELAY   2   (holding)             1    6   2  0
 65 DELAY   2   (holding)             1    6   1  0
 66 DELAY   2   (holding)             1    6   0  0
 67 EXEC    2 out pins, 1             1    7   0  0
 68 EXEC    3 jmp x-- bitloop [6]     0    7   6  0
 69 DELAY   2   (holding)             0    7   5  0
 70 DELAY   2   (holding)             0    7   4  0
 71 DELAY   2   (holding)             0    7   3  0
 72 DELAY   2   (holding)             0    7   2  0
 73 DELAY   2   (holding)             0    7   1  0
 74 DELAY   2   (holding)             0    7   0  0
 75 EXEC    2 out pins, 1             0    8   0  0
 76 EXEC    3 jmp x-- bitloop [6]    4294967295    8   6  0
 77 DELAY   0   (holding)            4294967295    8   5  0
 78 DELAY   0   (holding)            4294967295    8   4  0
 79 DELAY   0   (holding)            4294967295    8   3  0
 80 DELAY   0   (holding)            4294967295    8   2  0
 81 DELAY   0   (holding)            4294967295    8   1  0
 82 DELAY   0   (holding)            4294967295    8   0  0
 83 STALL   0 pull side 1 [7]        4294967295    8   0  1
 84 STALL   0 pull side 1 [7]        4294967295    8   0  1
 85 STALL   0 pull side 1 [7]        4294967295    8   0  1
 86 STALL   0 pull side 1 [7]        4294967295    8   0  1
 87 STALL   0 pull side 1 [7]        4294967295    8   0  1
 88 STALL   0 pull side 1 [7]        4294967295    8   0  1
 89 STALL   0 pull side 1 [7]        4294967295    8   0  1
 90 STALL   0 pull side 1 [7]        4294967295    8   0  1
 91 STALL   0 pull side 1 [7]        4294967295    8   0  1
 92 STALL   0 pull side 1 [7]        4294967295    8   0  1
 93 STALL   0 pull side 1 [7]        4294967295    8   0  1
 94 STALL   0 pull side 1 [7]        4294967295    8   0  1
 95 STALL   0 pull side 1 [7]        4294967295    8   0  1
 96 STALL   0 pull side 1 [7]        4294967295    8   0  1
 97 STALL   0 pull side 1 [7]        4294967295    8   0  1
 98 STALL   0 pull side 1 [7]        4294967295    8   0  1
 99 STALL   0 pull side 1 [7]        4294967295    8   0  1
