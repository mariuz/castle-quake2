{ Automatic render scale: lowers the 3D view's resolution while frames are
  slow and raises it again when they are fast (Options -> Auto Render
  Scale). Pure logic, fed with frame times, so it is tested without a GPU. }
unit QuakeAutoScale;

{$mode objfpc}{$H+}

interface

const
  { The lowest scale it picks, and its steps (percent) }
  AutoScaleMin = 50;
  AutoScaleStep = 10;
  { Average frame time over a window above which the scale goes down
    (below 40 frames a second), and below which it goes up (above 55) }
  AutoScaleSlowFrame = 1 / 40;
  AutoScaleFastFrame = 1 / 55;
  { Seconds of frames averaged before a change down / up }
  AutoScaleDownWindow = 2;
  AutoScaleUpWindow = 4;
  { Longer frames are hitches (a map load, a save), not the frame rate:
    they start a new window }
  AutoScaleHitch = 0.25;
  { After a step down, the scale that was too slow is not tried again for
    this long (no back and forth at a frame rate between the two) }
  AutoScaleRetryDelay = 30;

type
  TAutoRenderScale = class
  private
    FScale, FMaxScale: Integer;
    FWindowTime: Double;
    FWindowFrames: Integer;
    FSlowScale: Integer;
    FSlowTimer: Double;
    FLastAverage: Double;
    procedure SetMaxScale(const Value: Integer);
  public
    constructor Create;
    { Start a new window (after a map load, or when it is switched on) }
    procedure Reset;
    { Count one frame of Seconds; True when Scale changed }
    function AddFrame(const Seconds: Double): Boolean;
    { Percent the 3D view is drawn at, AutoScaleMin .. MaxScale }
    property Scale: Integer read FScale;
    { The highest scale it may use: the Render Scale option }
    property MaxScale: Integer read FMaxScale write SetMaxScale;
    { Average frame time of the window that made the last change }
    property LastAverage: Double read FLastAverage;
  end;

implementation

uses
  Math;

constructor TAutoRenderScale.Create;
begin
  inherited Create;
  FMaxScale := 100;
  FScale := 100;
end;

procedure TAutoRenderScale.SetMaxScale(const Value: Integer);
begin
  FMaxScale := Max(Value, AutoScaleMin);
  if FScale > FMaxScale then
    FScale := FMaxScale;
end;

procedure TAutoRenderScale.Reset;
begin
  FWindowTime := 0;
  FWindowFrames := 0;
end;

function TAutoRenderScale.AddFrame(const Seconds: Double): Boolean;
var
  Average: Double;
  Higher: Integer;
begin
  Result := False;
  if FSlowTimer > 0 then
    FSlowTimer := FSlowTimer - Min(Seconds, AutoScaleHitch);
  if (Seconds <= 0) or (Seconds > AutoScaleHitch) then
  begin
    Reset;
    Exit;
  end;
  FWindowTime := FWindowTime + Seconds;
  Inc(FWindowFrames);
  if FWindowTime < AutoScaleDownWindow then
    Exit;
  Average := FWindowTime / FWindowFrames;
  if (Average > AutoScaleSlowFrame) and (FScale > AutoScaleMin) then
  begin
    FSlowScale := FScale;
    FSlowTimer := AutoScaleRetryDelay;
    FScale := Max(AutoScaleMin, FScale - AutoScaleStep);
    FLastAverage := Average;
    Reset;
    Exit(True);
  end;
  if FWindowTime < AutoScaleUpWindow then
    Exit;
  Higher := Min(FMaxScale, FScale + AutoScaleStep);
  if (Average < AutoScaleFastFrame) and (Higher > FScale) and
     not ((FSlowTimer > 0) and (Higher >= FSlowScale)) then
  begin
    FScale := Higher;
    FLastAverage := Average;
    Reset;
    Exit(True);
  end;
  Reset;
end;

end.
