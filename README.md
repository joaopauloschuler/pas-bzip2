# pas-bzip2

A faithful port of [bzip2 / libbzip2 1.1.0](https://sourceware.org/bzip2/) (Julian Seward) from C to Free Pascal.

## Overview

bzip2 is a high-quality, block-sorting file compressor based on the Burrows–Wheeler transform (BWT), run-length encoding, and Huffman coding. This project ports the complete libbzip2 library to Free Pascal, targeting **bit-exact agreement with the C reference implementation** for both compression and decompression.

**Key properties:**
- Bit-exact compressed output matching the C libbzip2 reference
- Pure Pascal — no C code is compiled into the library itself
- Full public API: streaming, buffer-to-buffer, and stdio wrappers
- Exhaustively validated against the C reference across a wide range of inputs and block sizes
- x86_64 Linux target with FPC optimisation flags for tight inner loops

## API

All symbols mirror the `bzlib.h` interface exactly.

### Stream life-cycle

```pascal
function BZ2_bzCompressInit(strm: Pbz_stream;
    blockSize100k, verbosity, workFactor: Int32): Int32;
function BZ2_bzCompress(strm: Pbz_stream; action: Int32): Int32;
function BZ2_bzCompressEnd(strm: Pbz_stream): Int32;

function BZ2_bzDecompressInit(strm: Pbz_stream;
    verbosity, small: Int32): Int32;
function BZ2_bzDecompress(strm: Pbz_stream): Int32;
function BZ2_bzDecompressEnd(strm: Pbz_stream): Int32;
```

### Buffer-to-buffer convenience wrappers

```pascal
function BZ2_bzBuffToBuffCompress(dest: PChar; destLen: PUInt32;
    source: PChar; sourceLen: UInt32;
    blockSize100k, verbosity, workFactor: Int32): Int32;

function BZ2_bzBuffToBuffDecompress(dest: PChar; destLen: PUInt32;
    source: PChar; sourceLen: UInt32;
    small, verbosity: Int32): Int32;
```

### stdio wrappers

```pascal
function  BZ2_bzWriteOpen(bzerror: PInt32; f: THandle;
              blockSize100k, verbosity, workFactor: Int32): BZFILE;
procedure BZ2_bzWrite(bzerror: PInt32; b: BZFILE; buf: Pointer; len: Int32);
procedure BZ2_bzWriteClose(bzerror: PInt32; b: BZFILE; abandon: Int32;
              nbytes_in, nbytes_out: PUInt32);

function  BZ2_bzReadOpen(bzerror: PInt32; f: THandle;
              verbosity, small: Int32;
              unused: Pointer; nUnused: Int32): BZFILE;
function  BZ2_bzRead(bzerror: PInt32; b: BZFILE;
              buf: Pointer; len: Int32): Int32;
procedure BZ2_bzReadClose(bzerror: PInt32; b: BZFILE);
```

### zlib-compatible helpers

```pascal
function  BZ2_bzopen(path: PChar; mode: PChar): BZFILE;
function  BZ2_bzdopen(fd: Int32; mode: PChar): BZFILE;
function  BZ2_bzread(b: BZFILE; buf: Pointer; len: Int32): Int32;
function  BZ2_bzwrite(b: BZFILE; buf: Pointer; len: Int32): Int32;
function  BZ2_bzflush(b: BZFILE): Int32;
procedure BZ2_bzclose(b: BZFILE);
function  BZ2_bzerror(b: BZFILE; errnum: PInt32): PChar;
```

### Version query

```pascal
function BZ2_bzlibVersion: PChar;   // returns '1.1.0'
```

## Repository Layout

<pre>
/
├── <a href="src/">src/</a>
│   ├── <a href="src/pasbzip2.inc">pasbzip2.inc</a>               # Shared FPC compiler directives
│   ├── <a href="src/pasbzip2types.pas">pasbzip2types.pas</a>          # Primitive type aliases, bz_stream, error/action codes
│   ├── <a href="src/pasbzip2tables.pas">pasbzip2tables.pas</a>         # BZ2_crc32Table, BZ2_rNums (crctable.c / randtable.c)
│   ├── <a href="src/pasbzip2huffman.pas">pasbzip2huffman.pas</a>        # Huffman code-length assignment and decode-table builder
│   ├── <a href="src/pasbzip2blocksort.pas">pasbzip2blocksort.pas</a>      # BZ2_blockSort: fallbackSort + mainSort (blocksort.c)
│   ├── <a href="src/pasbzip2compress.pas">pasbzip2compress.pas</a>       # BZ2_compressBlock, bit-stream writer, MTF, sendMTFValues
│   ├── <a href="src/pasbzip2decompress.pas">pasbzip2decompress.pas</a>     # BZ2_decompress state machine, makeMaps_d, indexIntoF
│   ├── <a href="src/pasbzip2.pas">pasbzip2.pas</a>               # Public API: stream lifecycle, buffer wrappers, stdio
│   ├── <a href="src/bzip2.pas">bzip2.pas</a>                  # Command-line compressor and decompressor
│   ├── <a href="src/cbzip2.pas">cbzip2.pas</a>                 # External cdecl declarations of C reference (cbz_* aliases)
│   └── <a href="src/tests/">tests/</a>
│       ├── <a href="src/tests/TestCRC.pas">TestCRC.pas</a>            # Validate BZ2_crc32Table against C libbz2
│       ├── <a href="src/tests/TestHuffman.pas">TestHuffman.pas</a>        # Unit tests for Huffman primitives
│       ├── <a href="src/tests/TestBzOpen.pas">TestBzOpen.pas</a>         # File modes and descriptor handling
│       ├── <a href="src/tests/TestRobustness.pas">TestRobustness.pas</a>     # Damaged archives, API errors and buffer bounds
│       ├── <a href="src/tests/TestStreaming.pas">TestStreaming.pas</a>      # Incremental compression, flushes and concatenated streams
│       ├── <a href="src/tests/TestRoundTrip.pas">TestRoundTrip.pas</a>      # Compress → decompress, verify recovery
│       ├── <a href="src/tests/TestReferenceVectors.pas">TestReferenceVectors.pas</a>  # Decompress sample{1,2,3}.bz2 → byte-exact match
│       ├── <a href="src/tests/TestBitExactness.pas">TestBitExactness.pas</a>   # Pascal compress output == C libbz2 compress output
│       ├── <a href="src/tests/TestCrossCompat.pas">TestCrossCompat.pas</a>    # Pascal→C decompress and C→Pascal decompress
│       ├── <a href="src/tests/Benchmark.pas">Benchmark.pas</a>          # Pascal and C compression and decompression throughput
│       ├── <a href="src/tests/test_cli.py">test_cli.py</a>            # CLI I/O, verbose output and symlink regression tests
│       └── <a href="src/tests/build.sh">build.sh</a>               # Build the CLI, tests and benchmark or run the suite
├── <a href="bin/">bin/</a>
├── <a href="install_dependencies.sh">install_dependencies.sh</a>        # Install FPC, GCC, and other dependencies
└── <a href="README.md">README.md</a>
</pre>

## Requirements

- x86_64 Linux with Bash, GNU binutils and Free Pascal Compiler (FPC) 3.2.2 or later
- For the comparison tests and benchmark, GCC and the [bzip2 C source](https://github.com/libarchive/bzip2) version 1.1.0 at `../bzip2/`
- For the CLI tests, Python 3 with the `bz2` module. The close-error test also needs `strace` and permission to trace child processes.

## Building

Run the commands below from the repository root. The default build uses generic Pascal and puts the CLI, tests and benchmark in `bin/`.

```bash
src/tests/build.sh
```

Each full build compiles a private static archive from `../bzip2/` for the C comparisons. The tests and benchmark run without `LD_LIBRARY_PATH`. To build just the CLI without GCC or the sibling checkout, run `src/tests/build.sh --cli-only`.

On an AVX2-capable host, enable the hand-written x86-64 assembly routines and CPU tuning with the following flags. You can switch back by rerunning the default command. Each build uses a fresh directory for intermediate files.

```bash
src/tests/build.sh -dAVX2 -CfAVX2 -CpCOREI -OpCOREI
```

## Using the CLI

The build creates `bin/bunzip2` and `bin/bzcat` as relative symlinks to `bin/bzip2`. For file operations, use `-k` to keep the input. By default, successful compression and decompression replace the input file.

```bash
bin/bzip2 --help
printf 'hello\n' | bin/bzip2 -c | bin/bzcat
bin/bzip2 -k example.txt                  # create example.txt.bz2
bin/bzip2 -t example.txt.bz2              # test archive integrity
bin/bunzip2 -c example.txt.bz2            # decompress to stdout
```

### Forced decompression and trailing garbage

`-d` decodes concatenated bzip2 streams in order. After a complete stream
it ignores trailing garbage and warns unless `-q` is set. With `-df`, a bad
header triggers a copy if the input can be rewound.

| Input to `-df` | Regular file, including redirected stdin | Pipe |
|---|---|---|
| Plain data with an invalid first header | Original bytes | Original bytes |
| One or more complete streams | Decoded data | Decoded data |
| Complete streams followed by junk | Decoded data **plus the entire original input**, including the junk | Decoded data only |

The regular-file behavior matches bzip2 1.1.0, which rewinds to the start
on a bad header even after writing decoded data. On pipes the C reference
can lose buffered plain bytes or append unread junk when the rewind fails.
The Pascal CLI saves the first header for plain input and ignores junk after
completed streams on pipes. A truncated next header such as `BZh` still
causes exit status 2, even with `-f`.

## Running the Tests

GitHub Actions runs the full suite on every push and pull request. CI uses the [bzip2 1.1.0 reference at `1ea1ac1`](https://github.com/libarchive/bzip2/tree/1ea1ac188ad4b9cb662e3f8314673c63df95a589) in `../bzip2/`. On Ubuntu 24.04, install the build and test dependencies with `sudo apt-get install build-essential fp-compiler python3 strace`.

Run either configuration locally from the repository root. The AVX2 build requires an AVX2-capable host.

```bash
src/tests/build.sh --test
src/tests/build.sh --test -dAVX2 -CfAVX2 -CpCOREI -OpCOREI
```

Each command rebuilds the CLI and every `src/tests/Test*.pas` program, then runs the Pascal tests and `python3 src/tests/test_cli.py`. The benchmark is separate. To rerun an individual Pascal test, invoke its binary directly, for example `bin/TestCRC`.

| Test | What it checks |
|------|----------------|
| `TestCRC` | All 256 entries of `BZ2_crc32Table` match the C reference; `BZ_UPDATE_CRC` spot-checks pass |
| `TestHuffman` | Code-length assignment, code assignment, and decode-table construction for degenerate, small, and large symbol sets |
| `TestBzOpen` | Block size for `w0`, creation permissions, close-on-exec and handling of caller-supplied descriptors |
| `TestRobustness` | Corruption and truncation in both decoder modes, invalid parameters, buffer bounds and cleanup after allocation failures |
| `TestStreaming` | Status, byte counts and output match C on each run, flush and finish call. Both decoders handle one-byte buffers and preserve unused input across concatenated streams. |
| `TestRoundTrip` | Compress then decompress recovers the original for random, uniform, pattern, and edge-case buffers across all block sizes (bs=1..9) |
| `TestReferenceVectors` | The three bzip2 sample files (`sample1.bz2`, `sample2.bz2`, `sample3.bz2`) decompress to their exact reference output |
| `TestBitExactness` | Pascal-compressed output is byte-identical to C libbz2 output for all block sizes, work factors, and corpus types |
| `TestCrossCompat` | Pascal compress → C decompress, and C compress → Pascal decompress, both yield the original data |
| `test_cli.py` | I/O failures, truncation diagnostics, forced decompression from files and pipes, verbose sorting and CRCs, and the `bunzip2` and `bzcat` aliases |

## Running the Benchmark

Build with `src/tests/build.sh` (add the AVX2 flags above for that configuration).
The benchmark runs separately from the tests and needs no downloads.

```bash
bin/Benchmark --quick                       # smoke test with 3 samples
bin/Benchmark                               # 7 samples per codec and case
bin/Benchmark --samples=11 --csv > run.csv  # machine-readable results
bin/Benchmark path/to/data                  # use one file instead of the built-in datasets
```

Each dataset runs through the Pascal and C 1.1.0 buffer APIs at block sizes
1, 5 and 9, for both compression (work factor 30) and decompression (normal mode).
The built-in datasets use the files in the checkout next to `bin/`.

| Dataset | Contents in order |
|---------|-------------------|
| `source` | `src/pasbzip2.pas`, `pasbzip2blocksort.pas`, `pasbzip2compress.pas` and `pasbzip2decompress.pas` |
| `dvi` | TeX documents from `src/tests/vectors/sample1.ref` and `sample2.ref` |
| `bz2` | The corresponding `sample1.bz2` and `sample2.bz2` archives as input for recompression |
| `ascii` | 1 MiB of cycling printable ASCII (space through `~`) |
| `random` | 1 MiB of pseudorandom bytes from a fixed seed (`0xDEADBEEF`) |

`--quick` reduces the two synthetic inputs to 128 KiB each. An explicit
`--samples=N` (3–101) overrides the sample count in either mode. For your own
data, choose a nonempty file smaller than 2 GiB that fits in memory alongside
the compressed and output buffers. Tiny inputs give noisy results.

Each case warms up both codecs once, then alternates which runs first on each
pair of samples. Linux process CPU time excludes time spent waiting for the
scheduler. Only the buffer API call is timed. The benchmark checks the size and
every output byte after each call, including warm-ups. It uses a C-generated
stream as the compression reference and input to both decoders, and checks
decoded bytes against the original. Errors or mismatches cause a nonzero exit.

Rates are median **MiB/s** of original data in both directions. MAD is the
median absolute deviation of the rates as a percentage of their median.
`P/C` divides Pascal's median by C's, so 0.80 means Pascal processed 80% as
many bytes per CPU second. The compressed size is in bytes.

For comparisons, use the same machine at low load, record the checkout and
build flags, and repeat the run. Match rows by input size and CRC-32/BZIP2,
block size and operation. The `source` input changes as the code changes, so
save a fixed copy when comparing revisions. Check the spread and both rates
before interpreting small changes in the ratio.

## Correctness Guarantee

The test suite performs a multi-level validation:

1. **Table correctness** — CRC and randomisation tables match the C reference bit-for-bit.
2. **Algorithm correctness** — Huffman, block-sort, compress, and decompress units are individually unit-tested.
3. **Round-trip correctness** — Every compressed buffer decompresses to the original across all seeds, lengths, and block sizes.
4. **Bit-exact output** — The Pascal compressor produces the identical byte stream to C libbz2 for all tested inputs.
5. **Cross-compatibility** — Streams produced by each implementation are accepted by the other.

## References

- bzip2 home page and source: https://sourceware.org/bzip2/
- Julian Seward — *bzip2 and libbzip2, version 1.1.0* (original C implementation)
- Burrows, Wheeler — *A Block-sorting Lossless Data Compression Algorithm*, DEC SRC Technical Report 124, 1994
