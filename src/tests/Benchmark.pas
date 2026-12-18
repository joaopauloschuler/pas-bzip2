{$I pasbzip2.inc}
program Benchmark;

{ Compare the one-shot Pascal and C APIs on identical in-memory data. }

uses
  SysUtils, Classes, BaseUnix, Linux,
  pasbzip2types, pasbzip2tables, pasbzip2, cbzip2;

type
  TCodec = (PascalCodec, CCodec);
  TOperation = (Compress, Decompress);
  TSamples = array of Double;
  TStats = record
    Median, MadPercent: Double;
  end;

const
  MiB = 1024 * 1024;
  BlockSizes: array[0..2] of Integer = (1, 5, 9);
  CodecNames: array[TCodec] of string = ('Pascal', 'C');
  OperationNames: array[TOperation] of string = ('compress', 'decompress');
  CompilerVersion = {$I %FPCVERSION%};
  Target = {$I %FPCTARGETCPU%} + '-' + {$I %FPCTARGETOS%};
  Build = {$IFDEF AVX2} 'AVX2' {$ELSE} 'generic' {$ENDIF};
  ClockName = 'CLOCK_PROCESS_CPUTIME_ID';

var
  SampleCount: Integer = 7;
  SyntheticSize: Integer = MiB;
  CSV: Boolean = False;
  InputFile: string = '';

procedure ParseOptions;
var
  i, sampleOverride: Integer;
  arg: string;
begin
  sampleOverride := 0;
  for i := 1 to ParamCount do
  begin
    arg := ParamStr(i);
    if arg = '--help' then
    begin
      WriteLn('Usage: Benchmark [--quick] [--samples=N] [--csv] [FILE]');
      WriteLn('Without FILE, benchmark the five built-in datasets.');
      WriteLn('--quick      Use 3 samples and 128 KiB synthetic inputs.');
      WriteLn('--samples=N  Set samples per codec (3..101, default 7). Overrides --quick count.');
      WriteLn('--csv        Write a CSV table to stdout.');
      Halt(0);
    end
    else if arg = '--quick' then
    begin
      SampleCount := 3;
      SyntheticSize := 128 * 1024;
    end
    else if arg = '--csv' then
      CSV := True
    else if Pos('--samples=', arg) = 1 then
    begin
      sampleOverride := StrToIntDef(Copy(arg, 11), 0);
      if (sampleOverride < 3) or (sampleOverride > 101) then
        raise Exception.Create('Expected --samples=3..101');
    end
    else if (arg = '') or (arg[1] = '-') or (InputFile <> '') then
      raise Exception.Create('Unexpected argument "' + arg + '". Try --help.')
    else
      InputFile := arg;
  end;
  if sampleOverride <> 0 then SampleCount := sampleOverride;
end;

function ReadFiles(const Paths: array of string): TBytes;
var
  path: string;
  f: TFileStream;
  offset, count: SizeInt;
begin
  Result := nil;
  for path in Paths do
  begin
    f := TFileStream.Create(path, fmOpenRead or fmShareDenyWrite);
    try
      offset := Length(Result);
      count := f.Size;
      // FPC 3.2.2 ReadBuffer takes a signed LongInt byte count.
      if (count <= 0) or (count > High(LongInt) - offset) then
        raise Exception.Create('Empty or oversized input: ' + path);
      SetLength(Result, offset + count);
      f.ReadBuffer(Result[offset], count);
    finally
      f.Free;
    end;
  end;
end;

function Synthetic(RandomBytes: Boolean): TBytes;
var
  seed: UInt32;
  i: Integer;
begin
  Result := nil;
  SetLength(Result, SyntheticSize);
  seed := $DEADBEEF;
  for i := 0 to High(Result) do
    if RandomBytes then
    begin
      seed := UInt32(QWord(seed) * 1664525 + 1013904223);
      Result[i] := Byte(seed shr 24);
    end
    else
      Result[i] := Ord(' ') + i mod 95;
end;

function InputCRC(const Data: TBytes): string;
var
  crc: UInt32;
  b: Byte;
begin
  BZ_INITIALISE_CRC(crc);
  for b in Data do
    BZ_UPDATE_CRC(crc, b);
  BZ_FINALISE_CRC(crc);
  Result := IntToHex(crc, 8);
end;

function CpuNanoseconds: Int64;
var
  t: TTimeSpec;
begin
  if clock_gettime(CLOCK_PROCESS_CPUTIME_ID, @t) <> 0 then
    RaiseLastOSError;
  Result := t.tv_sec * 1000000000 + t.tv_nsec;
end;

function Median(var Values: TSamples): Double;
var
  i, j: Integer;
  value: Double;
begin
  // Insertion sort for the short sample lists.
  for i := 1 to High(Values) do
  begin
    value := Values[i];
    j := i;
    while (j > 0) and (Values[j - 1] > value) do
    begin
      Values[j] := Values[j - 1];
      Dec(j);
    end;
    Values[j] := value;
  end;
  Result := (Values[High(Values) div 2] + Values[Length(Values) div 2]) / 2;
end;

function Summarize(var Rates: TSamples): TStats;
var
  i: Integer;
begin
  Result.Median := Median(Rates);
  for i := 0 to High(Rates) do
    Rates[i] := Abs(Rates[i] - Result.Median);
  Result.MadPercent := 100 * Median(Rates) / Result.Median;
end;

function Measure(Codec: TCodec; Op: TOperation; BlockSize: Integer;
    const Source, Expected: TBytes; var Dest: TBytes): Double;
var
  start, elapsed: Int64;
  size: UInt32;
  ret: Int32;
  src, dst: PChar;
begin
  src := PChar(@Source[0]);
  dst := PChar(@Dest[0]);
  size := Length(Dest);
  // Don't let a previous call's correct output hide a short write.
  FillChar(Dest[0], size, $A5);
  start := CpuNanoseconds;
  if Op = Compress then
  begin
    if Codec = PascalCodec then
      ret := BZ2_bzBuffToBuffCompress(dst, @size, src, Length(Source), BlockSize, 0, 30)
    else
      ret := cbz_bzBuffToBuffCompress(dst, @size, src, Length(Source), BlockSize, 0, 30);
  end
  else
  begin
    if Codec = PascalCodec then
      ret := BZ2_bzBuffToBuffDecompress(dst, @size, src, Length(Source), 0, 0)
    else
      ret := cbz_bzBuffToBuffDecompress(dst, @size, src, Length(Source), 0, 0);
  end;
  elapsed := CpuNanoseconds - start;

  if ret <> BZ_OK then
    raise Exception.CreateFmt('%s %s returned %d', [CodecNames[Codec], OperationNames[Op], ret]);
  if (size <> Length(Expected)) or not CompareMem(dst, @Expected[0], size) then
    raise Exception.CreateFmt('%s %s output mismatch', [CodecNames[Codec], OperationNames[Op]]);
  if elapsed <= 0 then
    raise Exception.Create('CPU clock did not advance');
  if Op = Compress then
    Result := Length(Source) / MiB
  else
    Result := Length(Expected) / MiB;
  Result := Result * 1.0e9 / elapsed;
end;

procedure PrintHeader;
begin
  if CSV then
    WriteLn('corpus,input_bytes,crc32_bzip2,block_size_100k,compressed_bytes,operation,',
            'samples,pascal_median_mib_s,pascal_mad_pct,c_median_mib_s,c_mad_pct,',
            'pascal_over_c,fpc,target,build,pascal_version,c_version,clock')
  else
  begin
    WriteLn('FPC ', CompilerVersion, ' ', Target, ' ', Build,
            ' | Pascal ', BZ2_bzlibVersion, ' | C ', cbz_bzlibVersion);
    WriteLn(ClockName, ' | 1 warm-up + ', SampleCount, ' samples per codec, alternating order');
    WriteLn('Median uncompressed MiB/s and relative median absolute deviation (MAD)');
  end;
end;

procedure PrintRow(const Name, CRC: string; RawSize, PackedSize: SizeInt;
    BlockSize: Integer; Op: TOperation; const P, C: TStats);
var
  ratio: Double;
begin
  ratio := P.Median / C.Median;
  if CSV then
    WriteLn(AnsiQuotedStr(Name, '"'), ',', RawSize, ',', CRC, ',', BlockSize,
            ',', PackedSize, ',', OperationNames[Op], ',', SampleCount, ',',
            P.Median:0:6, ',', P.MadPercent:0:4, ',', C.Median:0:6, ',',
            C.MadPercent:0:4, ',', ratio:0:6, ',', CompilerVersion, ',', Target,
            ',', Build, ',', BZ2_bzlibVersion, ',', cbz_bzlibVersion, ',', ClockName)
  else
    WriteLn(Format('  %-10s %2d %11d %10.3f %6.2f%% %10.3f %6.2f%% %7.3fx',
                   [OperationNames[Op], BlockSize, PackedSize, P.Median, P.MadPercent,
                    C.Median, C.MadPercent, ratio]));
end;

procedure BenchmarkBlock(const Name, CRC: string; const Raw: TBytes; BlockSize: Integer);
var
  reference, source, expected, dest: TBytes;
  capacity, size: UInt32;
  ret, i: Integer;
  op: TOperation;
  rates: array[TCodec] of TSamples;

  procedure Sample(Codec: TCodec);
  begin
    rates[Codec][i] := Measure(Codec, op, BlockSize, source, expected, dest);
  end;

begin
  // Prepare one C stream for both decoders and all compression checks.
  capacity := Length(Raw) + Length(Raw) div 100 + 600;
  SetLength(reference, capacity);
  size := capacity;
  ret := cbz_bzBuffToBuffCompress(PChar(@reference[0]), @size, PChar(@Raw[0]),
                                 Length(Raw), BlockSize, 0, 30);
  if (ret <> BZ_OK) or (size = 0) or (size > capacity) then
    raise Exception.CreateFmt('Invalid C reference stream (status %d)', [ret]);
  SetLength(reference, size);
  SetLength(rates[PascalCodec], SampleCount);
  SetLength(rates[CCodec], SampleCount);
  for op := Low(TOperation) to High(TOperation) do
  begin
    if op = Compress then
    begin
      source := Raw;
      expected := reference;
      SetLength(dest, capacity);
    end
    else
    begin
      source := reference;
      expected := Raw;
      SetLength(dest, Length(Raw));
    end;
    Measure(PascalCodec, op, BlockSize, source, expected, dest);
    Measure(CCodec, op, BlockSize, source, expected, dest);
    for i := 0 to SampleCount - 1 do
      if Odd(i) then
      begin
        Sample(CCodec);
        Sample(PascalCodec);
      end
      else
      begin
        Sample(PascalCodec);
        Sample(CCodec);
      end;
    PrintRow(Name, CRC, Length(Raw), size, BlockSize, op,
             Summarize(rates[PascalCodec]), Summarize(rates[CCodec]));
  end;
end;

procedure BenchmarkCorpus(const Name: string; const Data: TBytes);
var
  blockSize: Integer;
  crc: string;
begin
  crc := InputCRC(Data);
  if not CSV then
  begin
    WriteLn;
    WriteLn(Name, ' | ', Length(Data), ' bytes | CRC-32/BZIP2 ', crc);
    WriteLn('  Operation  BS  Compressed     Pascal     MAD          C     MAD      P/C');
  end;
  for blockSize in BlockSizes do
    try
      BenchmarkBlock(Name, crc, Data, blockSize);
    except
      on e: Exception do
        raise Exception.CreateFmt('%s block size %d: %s', [Name, blockSize, e.Message]);
    end;
end;

procedure Run;
var
  src, vectors: string;
begin
  ParseOptions;
  PrintHeader;
  if InputFile <> '' then
  begin
    BenchmarkCorpus(InputFile, ReadFiles([InputFile]));
    Exit;
  end;

  src := ExpandFileName(ExtractFilePath(ParamStr(0)) + '../src/');
  vectors := src + 'tests/vectors/';
  BenchmarkCorpus('source', ReadFiles([src + 'pasbzip2.pas', src + 'pasbzip2blocksort.pas',
                                      src + 'pasbzip2compress.pas', src + 'pasbzip2decompress.pas']));
  BenchmarkCorpus('dvi', ReadFiles([vectors + 'sample1.ref', vectors + 'sample2.ref']));
  BenchmarkCorpus('bz2', ReadFiles([vectors + 'sample1.bz2', vectors + 'sample2.bz2']));
  BenchmarkCorpus('ascii', Synthetic(False));
  BenchmarkCorpus('random', Synthetic(True));
end;

begin
  try
    Run;
  except
    on e: Exception do
    begin
      WriteLn(StdErr, 'Benchmark failed: ', e.Message);
      Halt(1);
    end;
  end;
end.
