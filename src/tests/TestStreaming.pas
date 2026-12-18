{$I pasbzip2.inc}
program TestStreaming;

uses
  Math, SysUtils, pasbzip2types, pasbzip2, cbzip2;

const
  Decompress = -1;
  MaxOutput = 17;

procedure Check(ok: Boolean; const detail: string);
begin
  if not ok then raise Exception.Create(detail);
end;

procedure Status(const detail: string; actual, expected: Integer);
begin
  if actual <> expected then
    raise Exception.CreateFmt('%s expected %d, got %d', [detail, expected, actual]);
end;

// Give both libraries the same input window and separate output buffers.
// Check each call, including calls that only consume input or drain output.
function Step(var p, c: Tbz_stream; action, capacity: Integer; var dest: string): Integer;
var
  reference: array[0..MaxOutput-1] of Char;
  startIn, startOut: PChar;
  beforeIn, beforeOut, available, consumed, written: UInt32;
  code: Integer;
begin
  beforeIn := p.total_in_lo32;
  beforeOut := p.total_out_lo32;
  Check((capacity <= MaxOutput) and (beforeOut + capacity <= Length(dest)), 'output limit');
  available := p.avail_in;
  startIn := p.next_in;
  startOut := PChar(dest) + beforeOut;
  c.next_in := startIn;
  c.avail_in := available;
  p.next_out := startOut;
  c.next_out := @reference[0];
  p.avail_out := capacity;
  c.avail_out := capacity;
  if action = Decompress then
  begin
    code := cbz_bzDecompress(@c);
    Result := BZ2_bzDecompress(@p);
  end
  else
  begin
    code := cbz_bzCompress(@c, action);
    Result := BZ2_bzCompress(@p, action);
  end;
  if Result <> code then
    raise Exception.CreateFmt('action %d at input %d output %d returned %d, C returned %d',
                              [action, beforeIn, beforeOut, Result, code]);
  Check((p.avail_in = c.avail_in) and (p.avail_out = c.avail_out), 'different buffer usage');
  consumed := available - c.avail_in;
  written := capacity - c.avail_out;
  Check((p.next_in = startIn + consumed) and (p.next_out = startOut + written),
        'wrong buffer pointer');
  Check((p.total_in_lo32 = beforeIn + consumed) and (p.total_in_lo32 = c.total_in_lo32) and
        (p.total_out_lo32 = beforeOut + written) and (p.total_out_lo32 = c.total_out_lo32) and
        (p.total_in_hi32 = 0) and (p.total_out_hi32 = 0), 'wrong byte counters');
  if not CompareMem(startOut, @reference[0], written) then
    raise Exception.CreateFmt('action %d differs from C at output offset %d', [action, beforeOut]);
  // A repeated empty flush may legitimately do nothing and return to RUNNING.
  if (Result >= BZ_OK) and not ((action = BZ_FLUSH) and (Result = BZ_RUN_OK)) then
    Check((consumed > 0) or (written > 0), 'stream stalled');
end;

procedure StartEncoder(var p, c: Tbz_stream; const source: string);
begin
  FillChar(p, SizeOf(p), 0);
  FillChar(c, SizeOf(c), 0);
  Status('C compress init', cbz_bzCompressInit(@c, 1, 0, 0), BZ_OK);
  Status('compress init', BZ2_bzCompressInit(@p, 1, 0, 0), BZ_OK);
  p.next_in := PChar(source);
end;

procedure EndEncoder(var p, c: Tbz_stream);
begin
  Status('compress end', BZ2_bzCompressEnd(@p), BZ_OK);
  Status('C compress end', cbz_bzCompressEnd(@c), BZ_OK);
end;

function Encode(const source: string; inputSize, outputSize: Integer;
                const flushAt: array of Integer): string;
var
  p, c: Tbz_stream;
  offset: Integer;

  procedure Pump(action, count: Integer);
  var
    code: Integer;
  begin
    p.avail_in := count;
    repeat
      code := Step(p, c, action, outputSize, Result);
      case action of
        BZ_RUN: begin
          Status('run', code, BZ_RUN_OK);
          if p.avail_in = 0 then Break;
        end;
        BZ_FLUSH: begin
          if code = BZ_RUN_OK then Break;
          Status('flushing', code, BZ_FLUSH_OK);
        end;
        BZ_FINISH: begin
          if code = BZ_STREAM_END then Break;
          Status('finishing', code, BZ_FINISH_OK);
        end;
      end;
    until False;
    Check(p.avail_in = 0, 'unconsumed input');
  end;

  // Full chunks use RUN. A partial chunk goes directly to FLUSH or FINISH.
  procedure FeedTo(limit, action: Integer);
  begin
    while p.total_in_lo32 + inputSize <= limit do Pump(BZ_RUN, inputSize);
    Pump(action, limit - p.total_in_lo32);
  end;

begin
  SetLength(Result, Length(source) + Length(source) div 100 + 600 * (Length(flushAt) + 1));
  StartEncoder(p, c, source);
  try
    for offset in flushAt do FeedTo(offset, BZ_FLUSH);
    FeedTo(Length(source), BZ_FINISH);
    Status('after finish', Step(p, c, BZ_FINISH, 1, Result), BZ_SEQUENCE_ERROR);
    SetLength(Result, p.total_out_lo32);
  finally
    EndEncoder(p, c);
  end;
end;

procedure CheckSequence;
var
  p, c: Tbz_stream;
  action, code: Integer;
  addInput: Boolean;
  dest: string;
begin
  SetLength(dest, 2);
  for action := BZ_FLUSH to BZ_FINISH do
    for addInput := False to True do
    begin
      StartEncoder(p, c, 'ab');
      try
        p.avail_in := 1;
        code := Step(p, c, action, 1, dest);
        if action = BZ_FLUSH then Status('pending flush', code, BZ_FLUSH_OK)
        else Status('pending finish', code, BZ_FINISH_OK);
        if addInput then
        begin
          p.avail_in := 1;
          Status('extra input', Step(p, c, action, 1, dest), BZ_SEQUENCE_ERROR);
        end
        else
          Status('changed action', Step(p, c, BZ_RUN, 1, dest), BZ_SEQUENCE_ERROR);
      finally
        EndEncoder(p, c);
      end;
    end;
end;

procedure Decode(const archives, plain: array of string; small, inputSize, outputSize: Integer);
var
  p, c: Tbz_stream;
  source, dest: string;
  i, code, supplied, boundary: Integer;
begin
  source := '';
  for i := 0 to High(archives) do source := source + archives[i];
  source := source + #0'tail';
  FillChar(p, SizeOf(p), 0);
  FillChar(c, SizeOf(c), 0);
  p.next_in := PChar(source);
  supplied := 0;
  boundary := 0;
  for i := 0 to High(archives) do
  begin
    // Keep next_in and avail_in across members, including partial headers.
    Status('C decompress init', cbz_bzDecompressInit(@c, 0, small), BZ_OK);
    Status('decompress init', BZ2_bzDecompressInit(@p, 0, small), BZ_OK);
    try
      SetLength(dest, Length(plain[i]) + outputSize);
      repeat
        if p.avail_in = 0 then
        begin
          p.avail_in := Min(inputSize, Length(source) - supplied);
          Inc(supplied, p.avail_in);
        end;
        code := Step(p, c, Decompress, outputSize, dest);
        if code = BZ_STREAM_END then Break;
        Status('decompress', code, BZ_OK);
      until False;
      Inc(boundary, Length(archives[i]));
      Check((p.next_in = PChar(source) + boundary) and (p.avail_in = supplied - boundary),
            'wrong unused bytes at member boundary');
      Status('after stream end', Step(p, c, Decompress, 1, dest), BZ_SEQUENCE_ERROR);
      SetLength(dest, p.total_out_lo32);
      Check(dest = plain[i], 'wrong decompressed member');
    finally
      Status('decompress end', BZ2_bzDecompressEnd(@p), BZ_OK);
      Status('C decompress end', cbz_bzDecompressEnd(@c), BZ_OK);
    end;
  end;
end;

var
  plain, binary, flushed, empty, mixed, multi, split: string;
  i, small: Integer;
  seed: UInt32;
begin
  CheckSequence;
  plain := #0'abc' + StringOfChar('z', 520) + #255#0'xyz';
  flushed := Encode(plain, 1, 1, [0, 4, 4, 259, 523]);
  empty := Encode('', 1, 1, []);
  mixed := Encode(plain, 17, 3, [39, 271]);

  // Cross a 100k block boundary while RUN still has input to consume.
  SetLength(binary, 103017);
  seed := 42;
  for i := 1 to Length(binary) do
  begin
    seed := UInt32(seed * 1664525 + 1013904223);
    binary[i] := Chr(seed shr 24);
  end;
  multi := Encode(binary, 4093, MaxOutput, []);
  // Cross the same boundary inside FINISH and FLUSH with input still pending.
  Check(Encode(binary, MaxInt, 7, []) = multi, 'RUN chunking changed compressed bytes');
  split := Encode(binary, MaxInt, 7, [102000]);
  for small := 0 to 1 do
  begin
    Decode([multi], [binary], small, 1, 1);
    Decode([flushed, empty, mixed], [plain, '', plain], small, 1, 1);
    for i := 0 to 3 do
      Decode([flushed, empty, mixed], [plain, '', plain], small, Length(flushed) + i, 7);
    Decode([flushed, empty, split], [plain, '', binary], small, MaxInt, 11);
  end;
  WriteLn('PASS streaming compression, flush, tiny buffers and concatenated members against C');
end.
