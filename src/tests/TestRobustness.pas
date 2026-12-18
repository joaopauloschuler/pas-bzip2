{$I pasbzip2.inc}
program TestRobustness;

uses
  SysUtils, pasbzip2types, pasbzip2, cbzip2;

type
  TMode = (Compress, Fast, Small);

const
  ModeName: array[TMode] of string = ('compress', 'fast', 'small');
  Plain = 'one fish'#0'two fish'#10'red fish'#0'blue fish'#10'aaaaaaaaaaaa';

procedure Check(ok: Boolean; const detail: string);
begin
  if not ok then raise Exception.Create(detail);
end;

procedure Status(const detail: string; actual, expected: Integer);
begin
  if actual <> expected then
    raise Exception.CreateFmt('%s expected %d, got %d', [detail, expected, actual]);
end;

function ReferenceArchive(const source: string): string;
var
  n: UInt32;
begin
  n := Length(source) + 600;
  SetLength(Result, n);
  Status('C fixture', cbz_bzBuffToBuffCompress(PChar(Result), @n, PChar(source),
         Length(source), 1, 0, 0), BZ_OK);
  SetLength(Result, n);
end;

// Keep the destination deliberately unaligned, even when its capacity is zero.
procedure CheckBuffer(mode: TMode; const detail, source, expected: string;
                      capacity, expectedStatus: Integer);
const
  Guard = 'guard-bytes';
  LibraryName: array[Boolean] of string = ('Pascal', 'C');
var
  useC: Boolean;
  buffer, name: string;
  dest: PChar;
  n: UInt32;
  code: Integer;
begin
  for useC := False to True do
  begin
    name := Format('%s %s %s capacity %d', [LibraryName[useC], ModeName[mode], detail, capacity]);
    buffer := Guard + StringOfChar(#$CC, capacity) + Guard;
    dest := PChar(buffer) + Length(Guard);
    n := capacity;
    if mode = Compress then
    begin
      if useC then
        code := cbz_bzBuffToBuffCompress(dest, @n, PChar(source), Length(source), 1, 0, 0)
      else
        code := BZ2_bzBuffToBuffCompress(dest, @n, PChar(source), Length(source), 1, 0, 0);
    end
    else if useC then
      code := cbz_bzBuffToBuffDecompress(dest, @n, PChar(source), Length(source), Ord(mode = Small), 0)
    else
      code := BZ2_bzBuffToBuffDecompress(dest, @n, PChar(source), Length(source), Ord(mode = Small), 0);

    Check((Copy(buffer, 1, Length(Guard)) = Guard) and
          (Copy(buffer, Length(Guard) + capacity + 1, Length(Guard)) = Guard),
          name + ' wrote outside destination');
    Status(name, code, expectedStatus);
    if code = BZ_OK then
    begin
      Check(n = Length(expected), name + ' wrong output length');
      Check(Copy(buffer, Length(Guard) + 1, n) = expected, name + ' wrong output');
    end
    else
      Check(n = capacity, name + ' changed destLen on error');
  end;
end;

procedure CheckSizes(mode: TMode; const source, expected: string);
var
  capacity: Integer;
begin
  for capacity := 0 to Length(expected) - 1 do
    CheckBuffer(mode, 'short', source, expected, capacity, BZ_OUTBUFF_FULL);
  CheckBuffer(mode, 'exact', source, expected, Length(expected), BZ_OK);
  CheckBuffer(mode, 'spare', source, expected, Length(expected) + 1, BZ_OK);
end;

procedure CheckDamage(mode: TMode; const archive: string);
var
  i: Integer;

  procedure Flip(const detail: string; position, mask, code: Integer);
  var
    damaged: string;
  begin
    damaged := archive;
    damaged[position] := Chr(Ord(damaged[position]) xor mask);
    CheckBuffer(mode, detail, damaged, '', Length(Plain) + 1, code);
  end;

begin
  // String offsets start at 1. The ten-byte trailer can end in a partial byte.
  for i := 1 to 4 do
    Flip('magic byte ' + IntToStr(i), i, 1, BZ_DATA_ERROR_MAGIC);
  Flip('block marker', 5, 1, BZ_DATA_ERROR);
  Flip('block CRC', 11, 1, BZ_DATA_ERROR);
  Flip('BWT pointer', 15, $40, BZ_DATA_ERROR);
  Flip('coded payload', Length(archive) - 11, $80, BZ_DATA_ERROR);
  Flip('end marker', Length(archive) - 7, 1, BZ_DATA_ERROR);
  Flip('combined CRC', Length(archive) - 1, 1, BZ_DATA_ERROR);

  // A full destination takes precedence over EOF when the trailer is short.
  for i := 0 to Length(archive) - 1 do
    CheckBuffer(mode, 'prefix ' + IntToStr(i), Copy(archive, 1, i), '',
                Length(Plain) + 1, BZ_UNEXPECTED_EOF);
  CheckBuffer(mode, 'short trailer', Copy(archive, 1, Length(archive) - 1), '',
              Length(Plain), BZ_OUTBUFF_FULL);
end;

procedure CheckParameters;
var
  stream: Tbz_stream;
  src, dest: Char;
  n: UInt32;
begin
  FillChar(stream, SizeOf(stream), 0);
  Status('nil compressor', BZ2_bzCompressInit(nil, 1, 0, 0), BZ_PARAM_ERROR);
  Status('nil decoder', BZ2_bzDecompressInit(nil, 0, 0), BZ_PARAM_ERROR);
  Status('uninitialised compressor', BZ2_bzCompress(@stream, BZ_RUN), BZ_PARAM_ERROR);
  Status('uninitialised decoder', BZ2_bzDecompress(@stream), BZ_PARAM_ERROR);
  Status('block size 0', BZ2_bzCompressInit(@stream, 0, 0, 0), BZ_PARAM_ERROR);
  Status('block size 10', BZ2_bzCompressInit(@stream, 10, 0, 0), BZ_PARAM_ERROR);
  Status('work factor -1', BZ2_bzCompressInit(@stream, 1, 0, -1), BZ_PARAM_ERROR);
  Status('work factor 251', BZ2_bzCompressInit(@stream, 1, 0, 251), BZ_PARAM_ERROR);
  Status('verbosity -1', BZ2_bzDecompressInit(@stream, -1, 0), BZ_PARAM_ERROR);
  Status('small 2', BZ2_bzDecompressInit(@stream, 0, 2), BZ_PARAM_ERROR);
  Status('compress init', BZ2_bzCompressInit(@stream, 1, 0, 0), BZ_OK);
  Status('invalid action', BZ2_bzCompress(@stream, BZ_FINISH + 1), BZ_PARAM_ERROR);
  Status('compress end', BZ2_bzCompressEnd(@stream), BZ_OK);
  Status('second compress end', BZ2_bzCompressEnd(@stream), BZ_PARAM_ERROR);

  src := 'B';
  n := 1;
  Status('nil dest', BZ2_bzBuffToBuffCompress(nil, @n, @src, 1, 1, 0, 0), BZ_PARAM_ERROR);
  Status('nil length', BZ2_bzBuffToBuffCompress(@dest, nil, @src, 1, 1, 0, 0), BZ_PARAM_ERROR);
  Status('nil src', BZ2_bzBuffToBuffCompress(@dest, @n, nil, 0, 1, 0, 0), BZ_PARAM_ERROR);
  Status('verbosity 5', BZ2_bzBuffToBuffCompress(@dest, @n, @src, 1, 1, 5, 0), BZ_PARAM_ERROR);
  Status('nil dest', BZ2_bzBuffToBuffDecompress(nil, @n, @src, 1, 0, 0), BZ_PARAM_ERROR);
  Status('nil length', BZ2_bzBuffToBuffDecompress(@dest, nil, @src, 1, 0, 0), BZ_PARAM_ERROR);
  Status('nil src', BZ2_bzBuffToBuffDecompress(@dest, @n, nil, 0, 0, 0), BZ_PARAM_ERROR);
  Status('small -1', BZ2_bzBuffToBuffDecompress(@dest, @n, @src, 1, -1, 0), BZ_PARAM_ERROR);
end;

type
  PProbe = ^TProbe;
  TProbe = record
    calls, failAt: Integer;
    live: array[1..4] of Pointer;
  end;

function Allocate(opaque: Pointer; items, size: Int32): Pointer; cdecl;
begin
  with PProbe(opaque)^ do
  begin
    Inc(calls);
    Check(calls <= High(live), 'unexpected allocation');
    if calls = failAt then Exit(nil);
    GetMem(Result, items * size);
    live[calls] := Result;
  end;
end;

procedure Release(opaque, address: Pointer); cdecl;
var
  i: Integer;
begin
  with PProbe(opaque)^ do
    for i := 1 to calls do
      if (address <> nil) and (address = live[i]) then
      begin
        live[i] := nil;
        FreeMem(address);
        Exit;
      end;
  raise Exception.Create('invalid or duplicate free');
end;

procedure CheckAllocations(mode: TMode; const archive: string);
const
  // Encoder state, arr1, arr2, ftab. Decoder state, then tt or ll16 and ll4.
  Count: array[TMode] of Integer = (4, 2, 3);
var
  stream: Tbz_stream;
  probe: TProbe;
  fail, i: Integer;
  name: string;
begin
  for fail := 1 to Count[mode] do
  begin
    name := ModeName[mode] + ' allocation ' + IntToStr(fail);
    FillChar(probe, SizeOf(probe), 0);
    probe.failAt := fail;
    FillChar(stream, SizeOf(stream), 0);
    stream.opaque := @probe;
    stream.bzalloc := @Allocate;
    stream.bzfree := @Release;
    if mode = Compress then
      Status(name, BZ2_bzCompressInit(@stream, 1, 0, 0), BZ_MEM_ERROR)
    else if fail = 1 then
      Status(name, BZ2_bzDecompressInit(@stream, 0, Ord(mode = Small)), BZ_MEM_ERROR)
    else
    begin
      Status(name, BZ2_bzDecompressInit(@stream, 0, Ord(mode = Small)), BZ_OK);
      Check(probe.calls = 1, name + ' allocated before header');
      stream.next_in := PChar(archive);
      stream.avail_in := 4;
      Status(name, BZ2_bzDecompress(@stream), BZ_MEM_ERROR);
      Status(name + ' cleanup', BZ2_bzDecompressEnd(@stream), BZ_OK);
    end;
    Check(probe.calls >= fail, name + ' failure was not injected');
    Check(stream.state = nil, name + ' left stream state');
    for i := 1 to probe.calls do
      Check(probe.live[i] = nil, name + ' leaked allocation ' + IntToStr(i));
  end;
end;

var
  archive, empty: string;
  mode: TMode;
begin
  archive := ReferenceArchive(Plain);
  empty := ReferenceArchive('');
  CheckParameters;
  CheckSizes(Compress, Plain, archive);
  for mode := Fast to Small do
  begin
    CheckSizes(mode, archive, Plain);
    CheckSizes(mode, empty, '');
    CheckDamage(mode, archive);
  end;
  for mode := Compress to Small do
    CheckAllocations(mode, archive);
  WriteLn('PASS corrupted and truncated streams, buffer bounds, parameters and allocation failures');
end.
