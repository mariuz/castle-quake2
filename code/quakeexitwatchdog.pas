{ Exit watchdog for scripted runs (autotests, --map-report).

  After a script asks to quit, the main loop ends and the units are
  finalized. On CI's virtual display the process has sometimes stayed alive
  after that (after "Sound backend closed"), until CI killed it 10 minutes
  later. StartExitWatchdog starts a thread that ends the process at once if
  it is still running after the grace time, saying so on stdout. }
unit QuakeExitWatchdog;

{$mode objfpc}{$H+}

interface

{ Start the watchdog (once; later calls do nothing) }
procedure StartExitWatchdog(const GraceSeconds: Integer = 20);

{ A deadline for a whole scripted run: if it is still running after
  Seconds, say which demo command it was on (ScriptStep / ScriptSteps) and
  end the process with exit code 1, so CI fails at once with a reason
  instead of waiting for its own timeout. Once; 0 or less: none. }
procedure StartScriptDeadline(const Seconds: Integer);

{ A stall watchdog for scripted runs: if no frame ends (FrameBeat
  unchanged) for Seconds, say so with the demo command, and on Linux print
  every thread's backtrace through gdb (when installed), then say how long
  the stall lasted once frames come again. It never ends the process.
  Once; 0 or less: none. }
procedure StartStallWatchdog(const Seconds: Integer);

var
  { Incremented once a frame by the play view: the stall watchdog's beat }
  FrameBeat: Cardinal;

  { The camera of the frame being drawn (CGE position, direction, up), set
    by the play view before drawing: the stall watchdog prints it }
  StallView: array [0..8] of Single;

  { Updated by the demo script runner: the command being run (0-based) and
    how many there are; read by the deadline thread for its message }
  ScriptStep, ScriptSteps: Integer;

implementation

uses
  SysUtils, Classes {$ifdef UNIX}, BaseUnix, Unix{$endif};

var
  Started, DeadlineStarted, StallStarted: Boolean;
  Grace, Deadline, StallSeconds: Integer;

{$ifdef LINUX}
function prctl(Option: cint; Arg2, Arg3, Arg4, Arg5: culong): cint; cdecl; external 'c';

const
  PR_SET_PTRACER = $59616d61;
  PR_SET_PTRACER_ANY = culong(-1);

{ gdb's script: the threads' backtraces stop at our RTL's frames (no unwind
  information), so also list the return addresses into our program found on
  the main thread's stack: the callers of whatever it is stuck in }
const
  StackScanScript =
    'import gdb, struct' + LineEnding +
    'gdb.execute("thread 1")' + LineEnding +
    'sp = int(gdb.parse_and_eval("$sp"))' + LineEnding +
    'inf = gdb.selected_inferior()' + LineEnding +
    'size = 65536' + LineEnding +
    'mem = None' + LineEnding +
    'while mem is None and size >= 4096:' + LineEnding +
    '  try:' + LineEnding +
    '    mem = inf.read_memory(sp, size)' + LineEnding +
    '  except Exception:' + LineEnding +
    '    size //= 2' + LineEnding +
    'print("Main thread stack scan (return addresses into the program, innermost first):")' + LineEnding +
    'last = ""' + LineEnding +
    'count = 0' + LineEnding +
    'for i in range(0, (size // 8) if mem is not None else 0):' + LineEnding +
    '  v = struct.unpack_from("<Q", mem, i * 8)[0]' + LineEnding +
    '  if v < 0x400000 or v > 0x7fffffffffff: continue' + LineEnding +
    '  s = gdb.execute("info symbol %d" % v, to_string=True).strip()' + LineEnding +
    '  if s.startswith("No symbol") or "section .text" not in s or ".so" in s: continue' + LineEnding +
    '  s = s.split(" in section")[0]' + LineEnding +
    '  name = s.split(" + ")[0]' + LineEnding +
    '  if name == last: continue' + LineEnding +
    '  last = name' + LineEnding +
    '  print("  " + s)' + LineEnding +
    '  count += 1' + LineEnding +
    '  if count >= 60: break' + LineEnding;

function SourceArg(const ScriptFile: String): String;
begin
  if ScriptFile <> '' then
    Result := ' -ex "source ' + ScriptFile + '"'
  else
    Result := '';
end;

{ Print every thread's backtrace with gdb (Yama's ptrace_scope 1 only lets
  a parent trace: PR_SET_PTRACER lets the gdb we start attach to us) }
procedure PrintBacktraces;
var
  ScriptFile: String;
  F: TextFile;
begin
  if not FileExists('/usr/bin/gdb') then
  begin
    WriteLn('StallWatchdog: no gdb, no backtrace');
    Exit;
  end;
  ScriptFile := GetTempDir + 'castle-quake2-stack-' + IntToStr(FpGetpid) + '.py';
  try
    AssignFile(F, ScriptFile);
    Rewrite(F);
    Write(F, StackScanScript);
    CloseFile(F);
  except
    ScriptFile := '';
  end;
  prctl(PR_SET_PTRACER, PR_SET_PTRACER_ANY, 0, 0, 0);
  Flush(Output);
  fpSystem('/usr/bin/gdb -p ' + IntToStr(FpGetpid) +
    ' -batch -nx -ex "set pagination off" -ex "thread apply all bt 40"' +
    SourceArg(ScriptFile) + ' 2>&1' +
    ' | grep -v "^\[New LWP\|^Downloading\|^warning:"');
  if ScriptFile <> '' then
    DeleteFile(ScriptFile);
end;
{$endif}

function ViewText: String;
begin
  Result := Format('%g %g %g looking %g %g %g up %g %g %g',
    [StallView[0], StallView[1], StallView[2], StallView[3], StallView[4],
     StallView[5], StallView[6], StallView[7], StallView[8]]);
end;

function StallThread(Parameter: Pointer): PtrInt;
var
  LastBeat: Cardinal;
  Quiet: Integer; { tenths of a second without a new frame }
  Reported: Boolean;
begin
  Result := 0;
  LastBeat := FrameBeat;
  Quiet := 0;
  Reported := False;
  while True do
  begin
    Sleep(100);
    if FrameBeat <> LastBeat then
    begin
      if Reported then
      begin
        WriteLn('StallWatchdog: frames again after ', Quiet div 10, ' s');
        Flush(Output);
      end;
      LastBeat := FrameBeat;
      Quiet := 0;
      Reported := False;
      Continue;
    end;
    Inc(Quiet);
    if (not Reported) and (Quiet >= StallSeconds * 10) then
    begin
      Reported := True;
      WriteLn('StallWatchdog: no frame for ', StallSeconds,
        ' s (at demo command ', ScriptStep + 1, ' of ', ScriptSteps,
        '), drawing from ', ViewText);
      Flush(Output);
      {$ifdef LINUX}
      PrintBacktraces;
      {$endif}
      Flush(Output);
    end;
  end;
end;

procedure StartStallWatchdog(const Seconds: Integer);
begin
  if StallStarted or (Seconds <= 0) then
    Exit;
  {$if defined(WASI) or defined(CASTLE_DISABLE_THREADS)}
  Exit;
  {$endif}
  StallStarted := True;
  StallSeconds := Seconds;
  BeginThread(@StallThread, nil);
end;

function WatchdogThread(Parameter: Pointer): PtrInt;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to Grace * 10 do
    Sleep(100);
  { Still here: shutdown is stuck. Skip whatever blocks it. }
  WriteLn('ExitWatchdog: still running ', Grace, ' s after quitting, ending the process');
  Flush(Output);
  {$ifdef UNIX}
  FpExit(0);
  {$else}
  Halt(0);
  {$endif}
end;

function DeadlineThread(Parameter: Pointer): PtrInt;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to Deadline * 10 do
    Sleep(100);
  WriteLn('ExitWatchdog: the script did not finish within ', Deadline,
    ' s (at demo command ', ScriptStep + 1, ' of ', ScriptSteps, '), ending the process');
  Flush(Output);
  {$ifdef UNIX}
  FpExit(1);
  {$else}
  Halt(1);
  {$endif}
end;

procedure StartScriptDeadline(const Seconds: Integer);
begin
  if DeadlineStarted or (Seconds <= 0) then
    Exit;
  {$if defined(WASI) or defined(CASTLE_DISABLE_THREADS)}
  Exit;
  {$endif}
  DeadlineStarted := True;
  Deadline := Seconds;
  BeginThread(@DeadlineThread, nil);
end;

procedure StartExitWatchdog(const GraceSeconds: Integer);
begin
  if Started then
    Exit;
  {$if defined(WASI) or defined(CASTLE_DISABLE_THREADS)}
  Exit; { no threads (the web build); it has no shutdown to wait for anyway }
  {$endif}
  Started := True;
  Grace := GraceSeconds;
  { A plain thread (not TThread): nothing waits for it at exit }
  BeginThread(@WatchdogThread, nil);
end;

end.
