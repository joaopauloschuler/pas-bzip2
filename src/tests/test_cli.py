"""Run on Linux with python3 src/tests/test_cli.py [path/to/bzip2]."""

import bz2
import errno
import os
from pathlib import Path
import resource
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest


PROGRAM = Path(__file__).resolve().parents[2] / "bin/bzip2"
ENV = {k: v for k, v in os.environ.items() if k not in ("BZIP", "BZIP2")}
DATA = b"X" * 3000
ARCHIVE = bz2.compress(DATA)


def limit_file_size():
    # Allow a partial first write, then return EFBIG instead of killing the child.
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (1024, 1024))


def run(*args, **kwargs):
    return subprocess.run(args, env=ENV, capture_output=True, timeout=10, **kwargs)


class CliTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        self.plain = self.directory / "data"
        self.archive = self.directory / "data.bz2"

    def assert_io_failure(self, result, source, content, output):
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(b"I/O", result.stderr)
        self.assertEqual(source.read_bytes(), content)
        self.assertFalse(output.exists(), "partial output left behind")

    def test_short_write(self):
        for flag, content in [("-d", ARCHIVE), ("-df", DATA)]:
            with self.subTest(flag=flag):
                self.archive.write_bytes(content)
                result = run(PROGRAM, flag, self.archive, preexec_fn=limit_file_size)
                self.assert_io_failure(result, self.archive, content, self.plain)

    def test_short_compressed_write(self):
        content = os.urandom(3000)
        self.plain.write_bytes(content)
        result = run(PROGRAM, self.plain, preexec_fn=limit_file_size)
        self.assert_io_failure(result, self.plain, content, self.archive)

    def test_failed_read_is_not_eof(self):
        for flag, content in [("-d", ARCHIVE[:4]), ("-d", ARCHIVE),
                              ("-t", ARCHIVE), ("-df", DATA)]:
            with self.subTest(flag=flag, size=len(content)):
                # Keeping the writer open makes the next read return EAGAIN.
                reader, writer = os.pipe()
                try:
                    os.set_blocking(reader, False)
                    os.write(writer, content)
                    result = run(PROGRAM, flag, stdin=reader)
                finally:
                    os.close(reader)
                    os.close(writer)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(b"I/O", result.stderr)
                self.assertIn(os.strerror(errno.EAGAIN).encode(), result.stderr)

    def test_truncated_input(self):
        # C's perror reports the earlier terminal or output-file probe.
        truncated = ARCHIVE[:-1]
        self.archive.write_bytes(truncated)
        for args, source, target, hint in [
            (["-d"], "(stdin)", "(stdout)", errno.ENOTTY),
            (["-dc", "data.bz2"], "data.bz2", "(stdout)", 0),
            (["-d", "data.bz2"], "data.bz2", "data", errno.ENOENT),
        ]:
            with self.subTest(args=args):
                result = run(PROGRAM, *args, cwd=self.directory, input=truncated)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(result.stdout, b"")
                prefix = (
                    f"\n{PROGRAM.name}: Compressed file ends unexpectedly;\n"
                    "\tperhaps it is corrupted?  *Possible* reason follows.\n"
                    f"{PROGRAM.name}: {os.strerror(hint)}\n"
                    f"\tInput file = {source}, output file = {target}\n"
                )
                self.assertTrue(result.stderr.startswith(prefix.encode()), result.stderr)
                self.assertFalse(self.plain.exists())
                self.assertEqual(self.archive.read_bytes(), truncated)

        result = run(PROGRAM, "-dq", input=truncated)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(result.stderr, b"")

    @unittest.skipUnless(shutil.which("strace"), "close fault injection needs strace")
    def test_output_close_failure(self):
        for flag, source, content, output in [
            ("-z", self.plain, DATA, self.archive),
            ("-d", self.archive, ARCHIVE, self.plain),
            ("-d", self.archive, ARCHIVE + b"trailing junk", self.plain),
        ]:
            with self.subTest(flag=flag, size=len(content)):
                source.write_bytes(content)
                # Locate the output close without assuming a fixed fd or syscall count.
                trace = self.directory / "trace"
                prefix = ["strace", "-qq", "-y", "-e", "trace=close", "-o", trace]
                baseline = run(*prefix, PROGRAM, "-k", flag, source)
                if b"ptrace" in baseline.stderr and baseline.returncode:
                    self.skipTest("ptrace unavailable")
                self.assertEqual(baseline.returncode, 0, baseline.stderr)
                output.unlink()
                closes = [line for line in trace.read_text().splitlines()
                          if line.startswith("close(")]
                index = next(i for i, line in enumerate(closes, 1) if f"<{output}>" in line)
                result = run(*prefix, "-e", f"inject=close:error=EIO:when={index}",
                             PROGRAM, flag, source)
                self.assert_io_failure(result, source, content, output)
                source.unlink()

    def test_forced_decompression(self):
        # The C CLI rewinds on a bad header, even after decoding valid streams.
        # Pipes cannot rewind. Exercise both short and multi-buffer tails.
        plain = b"BZh!" + DATA * 4
        streams = ARCHIVE + bz2.compress(b"second")
        for content, decoded, rewind in [
            (plain, plain, False),
            (ARCHIVE, DATA, False),
            (streams, DATA + b"second", False),
            (ARCHIVE + b"junk", DATA, True),
            (streams + b"trailing junk" * 1000, DATA + b"second", True),
        ]:
            with self.subTest(length=len(content)):
                self.archive.write_bytes(content)
                file_result = run(PROGRAM, "-dfc", self.archive)
                pipe_result = run(PROGRAM, "-df", input=content)
                for result in (file_result, pipe_result):
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stderr, b"")
                self.assertEqual(file_result.stdout, decoded + (content if rewind else b""))
                self.assertEqual(pipe_result.stdout, decoded)

    def test_trailing_garbage(self):
        result = run(PROGRAM, "-d", input=ARCHIVE + b"junk")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, DATA)
        self.assertIn(b"trailing garbage after EOF ignored", result.stderr)

        # A partial next header is truncation, even with -f.
        result = run(PROGRAM, "-df", input=ARCHIVE + b"BZh")
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(result.stdout, DATA)
        self.assertIn(b"Compressed file ends unexpectedly", result.stderr)

    def test_verbose_compression(self):
        # Exact stderr from bzip2 1.1.0, including spaces after the final CRC.
        block = b"    block 1: crc = 0x648cbb73, combined CRC = 0x648cbb73, size = 3\n"
        sort = (b"        bucket sorting ...\n"
                b"        depth      1 has      0 unresolved strings\n"
                b"        reconstructing block ...\n")
        coding = (
            b"      3 in block, 4 after MTF & 1-2 coding, 3+2 syms in use\n"
            b"      initial group 2, [0 .. 3], has 3 syms (75.0%)\n"
            b"      initial group 1, [4 .. 4], has 1 syms (25.0%)\n"
            b"      pass 1: size is 1, grp uses are 0 1 \n"
            b"      pass 2: size is 1, grp uses are 1 0 \n"
            b"      pass 3: size is 1, grp uses are 1 0 \n"
            b"      pass 4: size is 1, grp uses are 1 0 \n"
            b"      bytes: mapping 7, selectors 2, code lengths 3, codes 1\n"
        )
        summary = (b"    final combined CRC = 0x648cbb73\n"
                   b"    0.079:1, 101.333 bits/byte, -1166.67% saved, 3 in, 38 out.\n")
        for flag, data, progress in [
            ("-vvc", b"", b"    final combined CRC = 0x00000000\n    no data compressed.\n"),
            ("-vvc", b"abc", block + summary),
            ("-vvvc", b"abc", block + coding + summary),
            ("-vvvvc", b"abc", block + sort + coding + summary),
        ]:
            with self.subTest(flag=flag, data=data):
                result = run(PROGRAM, flag, input=data)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, bz2.compress(data))
                self.assertEqual(result.stderr, b"  (stdin): \n" + progress)

    def test_verbose_summary_rounding(self):
        # 39 bytes out of 160 saves exactly 75.625%. C rounds ties to even.
        data = b"A" * 160
        result = run(PROGRAM, "-vc", input=data)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, bz2.compress(data))
        self.assertEqual(result.stderr,
                         b"  (stdin):  4.103:1,  1.950 bits/byte, 75.62% saved, 160 in, 39 out.\n")

    def test_verbose_sort_fallback(self):
        data = b"abc" * 4000
        result = run(PROGRAM, "-vvvvc", input=data)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, bz2.compress(data))
        self.assertIn(
            b"        main sort initialise ...\n"
            b"        bucket sorting ...\n"
            b"        qsort [0x61, 0x62]   done 0   this 4000\n"
            b"      108144 work, 12000 block, ratio  9.01\n"
            b"    too repetitive; using fallback sorting algorithm\n"
            b"        bucket sorting ...\n",
            result.stderr,
        )

    def test_verbose_decompression(self):
        # Two blocks at level 1, the first spanning multiple output buffers.
        data = bytes(range(256)) * 400
        archive = bz2.compress(data, compresslevel=1)
        for flag, progress in [
            ("-dvv", b"\n    [1: huff+mtf rt+rld]"
                     b"\n    [2: huff+mtf rt+rld]"),
            ("-dsvvv", b"\n    [1: huff+mtf rt+rld {0xe49508f3, 0xe49508f3}]"
                       b"\n    [2: huff+mtf rt+rld {0x9151a57c, 0x9151a57c}]"
                       b"\n    combined CRCs: stored = 0x587bb49b, computed = 0x587bb49b"),
        ]:
            with self.subTest(flag=flag):
                result = run(PROGRAM, flag, input=archive)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, data)
                self.assertEqual(result.stderr, b"  (stdin): " + progress + b"\n    done\n")

    def test_verbose_crc_errors(self):
        # First byte of the block CRC, then the combined CRC of an empty stream.
        bad_block = bytearray(ARCHIVE)
        bad_block[10] ^= 1
        bad_stream = bytearray(bz2.compress(b""))
        bad_stream[-1] ^= 1
        for archive, progress in [
            (bad_block, b"\n    [1: huff+mtf rt+rld {0xd04c26a0, 0xd14c26a0}]"),
            (bad_stream, b"\n    combined CRCs: stored = 0x00000001, computed = 0x00000000"),
        ]:
            with self.subTest(progress=progress):
                result = run(PROGRAM, "-tvvv", input=archive)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(result.stdout, b"")
                prefix = b"  (stdin): " + progress + b"data integrity (CRC) error in data\n"
                self.assertTrue(result.stderr.startswith(prefix), result.stderr)

    def test_bunzip2_symlink(self):
        alias = self.directory / "bunzip2"
        alias.symlink_to(PROGRAM)
        self.archive.write_bytes(ARCHIVE)
        result = run(alias, self.archive)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.plain.read_bytes(), DATA)
        self.assertFalse(self.archive.exists())

    def test_bzcat_symlink(self):
        alias = self.directory / "bzcat"
        alias.symlink_to(PROGRAM)
        self.archive.write_bytes(ARCHIVE)
        result = run(alias, self.archive)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, DATA)
        self.assertEqual(self.archive.read_bytes(), ARCHIVE)
        self.assertFalse(self.plain.exists())


if __name__ == "__main__":
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-"):
        PROGRAM = Path(sys.argv.pop(1)).resolve(strict=True)
    unittest.main()
