{$I pasbzip2.inc}
program TestBzOpen;

uses
  BaseUnix, SysUtils, pasbzip2;

const
  FD_CLOEXEC = 1;

procedure Check(ok: Boolean; const detail: string);
begin
  if not ok then raise Exception.Create(detail);
end;

procedure CheckPath(path: PChar);
var
  b: BZFILE;
  info: Stat;
  fd: THandle;
  header: array[0..3] of Char;
  value: Char;
begin
  b := BZ2_bzopen(path, 'w0');
  Check(b <> nil, 'bzopen w0 failed');
  try
    fd := PbzFile(b)^.handle;
    Check(fpFcntl(fd, F_GetFd) = FD_CLOEXEC, 'bzopen w0 missing close-on-exec');
    Check(fpFStat(fd, info) = 0, 'fstat failed');
    Check((info.st_mode and &777) = &664, 'expected mode 0666 with umask 0002');
    value := 'X';
    Check(BZ2_bzwrite(b, @value, 1) = 1, 'bzwrite failed');
  finally
    BZ2_bzclose(b);
  end;

  fd := fpOpen(path, O_RDONLY);
  Check(fd >= 0, 'open archive failed');
  try
    Check(fpRead(fd, header, SizeOf(header)) = SizeOf(header), 'short header');
    Check(header = 'BZh1', 'w0 did not select block size 1');
  finally
    fpClose(fd);
  end;

  b := BZ2_bzopen(path, 'rs');
  Check(b <> nil, 'bzopen rs failed');
  try
    Check(fpFcntl(PbzFile(b)^.handle, F_GetFd) = FD_CLOEXEC,
          'bzopen rs missing close-on-exec');
    value := #0;
    Check((BZ2_bzread(b, @value, 1) = 1) and (value = 'X'), 'bzread failed');
  finally
    BZ2_bzclose(b);
  end;
end;

procedure CheckDescriptor(path: PChar; flags: cint);
var
  fd: THandle;
  b: BZFILE;
begin
  fd := fpOpen(path, O_RDONLY);
  Check(fd >= 0, 'open archive failed');
  Check(fpFcntl(fd, F_SetFd, flags) = 0, 'setting descriptor flags failed');
  Check(BZ2_bzdopen(fd, 'w') = nil, 'bzdopen accepted a read-only fd for writing');
  b := BZ2_bzdopen(fd, 'r');
  Check(b <> nil, 'bzdopen failed');
  try
    Check(fpFcntl(fd, F_GetFd) = flags, 'bzdopen changed descriptor flags');
  finally
    BZ2_bzclose(b);
  end;
  Check(fpFcntl(fd, F_GetFd) = -1, 'bzclose left the descriptor open');
  Check(BZ2_bzdopen(fd, 'r') = nil, 'bzdopen accepted a closed fd');
end;

// A named file or a descriptor passed to bzdopen can have fd 0 too.
procedure CheckStdinOwnership(path: PChar);
var
  saved, fd: THandle;
  b: BZFILE;
begin
  saved := fpDup(StdInputHandle);
  if saved >= 0 then fpClose(StdInputHandle);
  try
    b := BZ2_bzopen(path, 'r');
    Check(b <> nil, 'opening a path on fd 0 failed');
    fd := PbzFile(b)^.handle;
    BZ2_bzclose(b);
    Check(fd = StdInputHandle, 'expected a path to reuse fd 0');
    Check(fpFcntl(fd, F_GetFd) = -1, 'bzclose leaked a named file on fd 0');

    fd := fpOpen(path, O_RDONLY);
    Check(fd = StdInputHandle, 'expected stdin to reuse fd 0');
    b := BZ2_bzopen(nil, 'r');
    Check(b <> nil, 'opening stdin failed');
    BZ2_bzclose(b);
    Check(fpFcntl(fd, F_GetFd) >= 0, 'bzclose closed borrowed stdin');

    b := BZ2_bzdopen(fd, 'r');
    Check(b <> nil, 'bzdopen on fd 0 failed');
    BZ2_bzclose(b);
    Check(fpFcntl(fd, F_GetFd) = -1, 'bzclose leaked fd 0 from bzdopen');
  finally
    if saved >= 0 then
    begin
      fpDup2(saved, StdInputHandle);
      fpClose(saved);
    end;
  end;
end;

var
  dir, path: string;
  oldMask: mode_t;
begin
  dir := GetTempFileName('', 'TestBzOpen');
  Check(fpMkdir(dir, &700) = 0, 'creating test directory failed');
  path := dir + '/test.bz2';
  oldMask := fpUmask(&002);
  try
    CheckPath(PChar(path));
    CheckDescriptor(PChar(path), 0);
    CheckDescriptor(PChar(path), FD_CLOEXEC);
    CheckStdinOwnership(PChar(path));
  finally
    fpUmask(oldMask);
    DeleteFile(path);
    RemoveDir(dir);
  end;
  WriteLn('PASS bzopen and bzdopen');
end.
