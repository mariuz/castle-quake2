{
  Copyright 2026 Castle Quake 2 contributors.

  This file is part of Castle Quake 2, distributed under GNU GPL v2 or later.
}

{ The warp of what is seen through water from above: the map's
  translucent liquid surfaces as horizontal rectangles (WaterSurfaceRects),
  and a screen effect that shifts the pixels whose view ray crosses one of
  them on the way down (TQuakeWaterViewEffect). Quake 2's renderers only
  warp the liquid's own texture; this is our own addition, like the
  refraction of later ports. }
unit QuakeWaterView;

{$mode objfpc}{$H+}

interface

uses
  CastleVectors, CastleUtils, X3DNodes, X3DFields, CastleRenderOptions, QuakeBsp;

const
  { The nearest surfaces the effect gets each frame }
  MaxWaterViewRects = 24;
  { Surfaces further away aren't sent (the shift would be under a pixel) }
  WaterViewRange = 1536;

type
  { A horizontal liquid surface: Quake coordinates }
  TWaterRect = record
    MinX, MinY, MaxX, MaxY, Z: Single;
  end;
  TWaterRectList = array of TWaterRect;

{ Distance of a point from a water rectangle }
function WaterRectDistance(const R: TWaterRect; const P: TVector3): Single;

{ The world's translucent warped (SURF_WARP with SURF_TRANS33 / 66)
  horizontal faces, as their bounds (exact for the usual axis-aligned
  pools), merged where that stays exact. }
function WaterSurfaceRects(const Bsp: TQuakeBsp): TWaterRectList;

{ Merge rectangles at the same height (within 1 unit) whose common bounds
  they cover exactly: side by side with the same extent the other way, or
  one inside the other; until none do. }
procedure MergeWaterRects(var Rects: TWaterRectList);

{ Indices of the (at most Count) rectangles nearest to Eye }
function NearestWaterRects(const Rects: TWaterRectList; const Eye: TVector3;
  const Count: Integer): TInt32List;

type
  { The screen effect: reads depth, rebuilds each pixel's position, and if
    the ray from the eye to it goes down through one of the rectangles,
    takes the colour from a pixel shifted by sines of where it crossed the
    surface (more for deeper points, less far away). }
  TQuakeWaterViewEffect = class
  strict private
    FNode: TScreenEffectNode;
    FRects: array[0..MaxWaterViewRects - 1] of TSFVec4f;
    FHeights: array[0..MaxWaterViewRects - 1] of TSFFloat;
    FTime: TSFFloat;
    FEye: TSFVec3f;
    FInvViewProjection: TSFMatrix4f;
    FShown: Integer;
  public
    constructor Create;
    { Send the surfaces nearest to Eye (Quake coordinates) and the view;
      disabled when Active is False or no surface is given. }
    procedure Apply(const Active: Boolean; const Rects: TWaterRectList;
      const Eye: TVector3; const Time: Single;
      const ViewMatrix, ProjectionMatrix: TMatrix4);
    { Added to a viewport with AddScreenEffect (owned by it then) }
    property Node: TScreenEffectNode read FNode;
    { How many surfaces the last Apply sent }
    property Shown: Integer read FShown;
  end;

implementation

uses
  SysUtils, Math, QuakeLight;

function WaterRectDistance(const R: TWaterRect; const P: TVector3): Single;
var
  DX, DY, DZ: Single;
begin
  DX := Max(Max(R.MinX - P.X, 0), P.X - R.MaxX);
  DY := Max(Max(R.MinY - P.Y, 0), P.Y - R.MaxY);
  DZ := P.Z - R.Z;
  Result := Sqrt(Sqr(DX) + Sqr(DY) + Sqr(DZ));
end;

procedure MergeWaterRects(var Rects: TWaterRectList);
var
  I, J: Integer;
  Merged: Boolean;
begin
  repeat
    Merged := False;
    I := 0;
    while I < Length(Rects) do
    begin
      J := I + 1;
      while J < Length(Rects) do
      begin
        if (Abs(Rects[I].Z - Rects[J].Z) <= 1) and (
           { side by side along X, the same Y extent }
           ((Abs(Rects[I].MinY - Rects[J].MinY) <= 1) and (Abs(Rects[I].MaxY - Rects[J].MaxY) <= 1) and
            (Rects[J].MinX <= Rects[I].MaxX + 1) and (Rects[I].MinX <= Rects[J].MaxX + 1)) or
           { side by side along Y, the same X extent }
           ((Abs(Rects[I].MinX - Rects[J].MinX) <= 1) and (Abs(Rects[I].MaxX - Rects[J].MaxX) <= 1) and
            (Rects[J].MinY <= Rects[I].MaxY + 1) and (Rects[I].MinY <= Rects[J].MaxY + 1)) or
           { one inside the other (a face and its back) }
           ((Rects[J].MinX >= Rects[I].MinX - 1) and (Rects[J].MaxX <= Rects[I].MaxX + 1) and
            (Rects[J].MinY >= Rects[I].MinY - 1) and (Rects[J].MaxY <= Rects[I].MaxY + 1)) or
           ((Rects[I].MinX >= Rects[J].MinX - 1) and (Rects[I].MaxX <= Rects[J].MaxX + 1) and
            (Rects[I].MinY >= Rects[J].MinY - 1) and (Rects[I].MaxY <= Rects[J].MaxY + 1))) then
        begin
          Rects[I].MinX := Min(Rects[I].MinX, Rects[J].MinX);
          Rects[I].MinY := Min(Rects[I].MinY, Rects[J].MinY);
          Rects[I].MaxX := Max(Rects[I].MaxX, Rects[J].MaxX);
          Rects[I].MaxY := Max(Rects[I].MaxY, Rects[J].MaxY);
          Rects[J] := Rects[High(Rects)];
          SetLength(Rects, Length(Rects) - 1);
          Merged := True;
        end else
          Inc(J);
      end;
      Inc(I);
    end;
  until not Merged;
end;

function WaterSurfaceRects(const Bsp: TQuakeBsp): TWaterRectList;
var
  F, V, N: Integer;
  Face: TBSPFace;
  Flags: LongInt;
  P: TVector3;
  R: TWaterRect;
begin
  Result := nil;
  if (Bsp = nil) or (Length(Bsp.Models) = 0) then
    Exit;
  for F := Bsp.Models[0].FirstFace to Bsp.Models[0].FirstFace + Bsp.Models[0].NumFaces - 1 do
  begin
    if (F < 0) or (F > High(Bsp.Faces)) then
      Continue;
    Face := Bsp.Faces[F];
    if (Face.TexInfoId < 0) or (Face.TexInfoId > High(Bsp.TexInfos)) or (Face.NumEdges < 3) then
      Continue;
    Flags := Bsp.TexInfos[Face.TexInfoId].Flags;
    if ((Flags and SURF_WARP) = 0) or ((Flags and (SURF_TRANS33 or SURF_TRANS66)) = 0) then
      Continue;
    if Abs(Bsp.Planes[Face.PlaneId].Normal.Z) < 0.99 then
      Continue;
    N := Face.NumEdges;
    for V := 0 to N - 1 do
    begin
      P := Bsp.GetFaceVertex(F, V);
      if V = 0 then
      begin
        R.MinX := P.X; R.MaxX := P.X;
        R.MinY := P.Y; R.MaxY := P.Y;
        R.Z := P.Z;
      end else
      begin
        R.MinX := Min(R.MinX, P.X); R.MaxX := Max(R.MaxX, P.X);
        R.MinY := Min(R.MinY, P.Y); R.MaxY := Max(R.MaxY, P.Y);
      end;
    end;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := R;
  end;
  MergeWaterRects(Result);
end;

function NearestWaterRects(const Rects: TWaterRectList; const Eye: TVector3;
  const Count: Integer): TInt32List;
var
  I, J, K: Integer;
  D: array of Single;
begin
  Result := TInt32List.Create;
  SetLength(D, Length(Rects));
  for I := 0 to High(Rects) do
    D[I] := WaterRectDistance(Rects[I], Eye);
  { Insertion into a sorted list of at most Count }
  for I := 0 to High(Rects) do
  begin
    K := Result.Count;
    for J := 0 to Result.Count - 1 do
      if D[I] < D[Result[J]] then
      begin
        K := J;
        Break;
      end;
    if K < Count then
    begin
      Result.Insert(K, I);
      if Result.Count > Count then
        Result.Delete(Result.Count - 1);
    end;
  end;
end;

{ TQuakeWaterViewEffect }

constructor TQuakeWaterViewEffect.Create;
var
  Shader: TComposedShaderNode;
  Part: TShaderPartNode;
  Code: String;
  I: Integer;
begin
  inherited Create;
  Code :=
    'uniform float q2w_time;' + LineEnding +
    'uniform vec3 q2w_eye;' + LineEnding +
    'uniform mat4 q2w_inv_view_projection;' + LineEnding;
  for I := 0 to MaxWaterViewRects - 1 do
    Code := Code + Format('uniform vec4 q2w_rect%d;' + LineEnding + 'uniform float q2w_h%d;' + LineEnding, [I, I]);
  Code := Code +
    'vec3 q2w_world(vec2 pos01, float depth)' + LineEnding +
    '{' + LineEnding +
    '  vec4 w = q2w_inv_view_projection * vec4(pos01 * 2.0 - 1.0, depth * 2.0 - 1.0, 1.0);' + LineEnding +
    '  return w.xyz / w.w;' + LineEnding +
    '}' + LineEnding +
    { How deep below the surface pt is when the ray from the eye goes down
      through it (r: x and z bounds, CGE coordinates), else 0; c gets the
      crossing point }
    'float q2w_through(vec4 r, float h, vec3 pt, inout vec3 c)' + LineEnding +
    '{' + LineEnding +
    '  if (q2w_eye.y <= h || pt.y >= h - 0.5) return 0.0;' + LineEnding +
    '  vec3 x = mix(q2w_eye, pt, (q2w_eye.y - h) / (q2w_eye.y - pt.y));' + LineEnding +
    '  if (x.x < r.x || x.x > r.z || x.z < r.y || x.z > r.w) return 0.0;' + LineEnding +
    '  c = x;' + LineEnding +
    '  return h - pt.y;' + LineEnding +
    '}' + LineEnding +
    'float q2w_below(vec3 pt, inout vec3 c)' + LineEnding +
    '{' + LineEnding +
    '  float b = 0.0;' + LineEnding;
  for I := 0 to MaxWaterViewRects - 1 do
    Code := Code + Format('  b = max(b, q2w_through(q2w_rect%0:d, q2w_h%0:d, pt, c));' + LineEnding, [I]);
  Code := Code +
    '  return b;' + LineEnding +
    '}' + LineEnding +
    'void main(void)' + LineEnding +
    '{' + LineEnding +
    '  ivec2 p = screen_position();' + LineEnding +
    '  float depth = screen_get_depth_fast(p);' + LineEnding +
    '  vec3 c = vec3(0.0);' + LineEnding +
    '  float below = 0.0;' + LineEnding +
    '  vec3 pt = q2w_world(screenf_01_position, depth);' + LineEnding +
    '  if (depth < 0.99999) below = q2w_below(pt, c);' + LineEnding +
    '  if (below <= 0.0)' + LineEnding +
    '  {' + LineEnding +
    '    gl_FragColor = screen_get_color(p);' + LineEnding +
    '    return;' + LineEnding +
    '  }' + LineEnding +
    { The shift: up to 2 units at the bottom, ramping in over the first 48
      units of depth, as seen from the distance of the point (at most
      1/80 of the screen height, about Quake 2's underwater warp); the pattern
      is fixed on the surface (8 units a radian, like the liquid's own
      warp) and moves with time }
    '  float dist = max(length(pt - q2w_eye), 16.0);' + LineEnding +
    '  float units = 2.0 * clamp(below / 48.0, 0.0, 1.0);' + LineEnding +
    '  vec2 size = vec2(float(screen_width), float(screen_height));' + LineEnding +
    '  float amp = min(units / dist * size.y * 0.5, size.y / 80.0);' + LineEnding +
    '  vec2 q = screenf_position() + amp * vec2(sin(c.z * 0.125 + q2w_time * 2.0), sin(c.x * 0.125 + q2w_time * 2.0));' + LineEnding +
    '  q = clamp(q, vec2(0.5), size - vec2(0.5));' + LineEnding +
    { Only take colours that are under water too, so the shore doesn't
      bleed in }
    '  vec3 c2 = vec3(0.0);' + LineEnding +
    '  float depth2 = screen_get_depth_fast(ivec2(q));' + LineEnding +
    '  if (depth2 < 0.99999 && q2w_below(q2w_world(q / size, depth2), c2) > 0.0)' + LineEnding +
    '    gl_FragColor = screenf_get_color(q);' + LineEnding +
    '  else' + LineEnding +
    '    gl_FragColor = screen_get_color(p);' + LineEnding +
    '}';
  Part := TShaderPartNode.Create;
  Part.ShaderType := stFragment;
  Part.Contents := Code;
  Shader := TComposedShaderNode.Create;
  Shader.SetParts([Part]);
  FTime := TSFFloat.Create(Shader, True, 'q2w_time', 0);
  Shader.AddCustomField(FTime);
  FEye := TSFVec3f.Create(Shader, True, 'q2w_eye', TVector3.Zero);
  Shader.AddCustomField(FEye);
  FInvViewProjection := TSFMatrix4f.Create(Shader, True, 'q2w_inv_view_projection', TMatrix4.Identity);
  Shader.AddCustomField(FInvViewProjection);
  for I := 0 to MaxWaterViewRects - 1 do
  begin
    FRects[I] := TSFVec4f.Create(Shader, True, Format('q2w_rect%d', [I]), Vector4(1, 1, -1, -1));
    Shader.AddCustomField(FRects[I]);
    FHeights[I] := TSFFloat.Create(Shader, True, Format('q2w_h%d', [I]), -1e9);
    Shader.AddCustomField(FHeights[I]);
  end;
  FNode := TScreenEffectNode.Create;
  FNode.SetShaders([Shader]);
  FNode.NeedsDepth := True;
  FNode.Enabled := False;
end;

procedure TQuakeWaterViewEffect.Apply(const Active: Boolean; const Rects: TWaterRectList;
  const Eye: TVector3; const Time: Single;
  const ViewMatrix, ProjectionMatrix: TMatrix4);
var
  Nearest: TInt32List;
  I, Count: Integer;
  R: TWaterRect;
  Inv: TMatrix4;
begin
  Count := 0;
  if Active and (Length(Rects) > 0) then
  begin
    Nearest := NearestWaterRects(Rects, Eye, MaxWaterViewRects);
    try
      for I := 0 to Nearest.Count - 1 do
      begin
        R := Rects[Nearest[I]];
        if WaterRectDistance(R, Eye) > WaterViewRange then
          Break;
        { Seen from below: nothing to warp through this one }
        if Eye.Z <= R.Z then
          Continue;
        { CGE: X = Quake X, Y = Quake Z, Z = -Quake Y }
        FRects[Count].Send(Vector4(R.MinX, -R.MaxY, R.MaxX, -R.MinY));
        FHeights[Count].Send(R.Z);
        Inc(Count);
      end;
    finally
      Nearest.Free;
    end;
  end;
  for I := Count to FShown - 1 do
    FHeights[I].Send(-1e9);
  FShown := Count;
  if (Count > 0) <> FNode.Enabled then
    FNode.Enabled := Count > 0;
  if Count = 0 then
    Exit;
  if not (ProjectionMatrix * ViewMatrix).TryInverse(Inv) then
    Inv := TMatrix4.Identity;
  FInvViewProjection.Send(Inv);
  FEye.Send(QuakeToCge(Eye));
  FTime.Send(Time);
end;

end.
