{ Quake II Remastered's fog: the worldspawn / trigger_fog keys (fog_*,
  heightfog_*), a player's fog with its timed transitions, and the screen
  effect that draws it.

  Facts from id's quake2-rerelease-dll (GPLv2: no code copied): the key
  names and their "_off" twins, trigger_fog's spawnflags (AFFECT_FOG 1,
  AFFECT_HEIGHTFOG 2, INSTANTANEOUS 4, FORCE 8, BLEND 16), its delay (0.5 s
  by default, the delay of the entity giving the values), wait, target
  (another entity's values), the direction test on the player's velocity
  and the blend by position. How the values become fog is in the
  remaster's renderer, which id did not release, so the drawing here is
  our own: fog_density like Fitzquake's "fog" command (GL_EXP2 with
  density / 64 per unit), the sky mixed with the fog colour by
  fog_sky_factor, and height fog as an exponential fog falling off with
  height, coloured from heightfog_start_color at heightfog_start_dist to
  heightfog_end_color at heightfog_end_dist. }
unit QuakeFog;

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

interface

uses
  CastleVectors, X3DNodes, X3DFields, CastleRenderOptions,
  QuakeBsp;

type
  TSingleArray = array of Single;

const
  { trigger_fog spawnflags }
  FOG_AFFECT_FOG = 1;
  FOG_AFFECT_HEIGHTFOG = 2;
  FOG_INSTANTANEOUS = 4;
  FOG_FORCE = 8;
  FOG_BLEND = 16;
  { trigger_fog's transition when its value entity has no delay }
  DefaultFogDelay = 0.5;
  { Density units per world unit (Fitzquake's fog density / 64) }
  FogDensityScale = 1 / 64;
  { Height fog falloff per world unit (falloff 1 = e times thinner every
    64 units up) }
  HeightFogFalloffScale = 1 / 64;
  { Distance the sky counts as for height fog }
  FogSkyDistance = 8192;

type
  TQuakeFog = record
    { Fog: density 0..1 (0 = none), colour 0..1, the share of it on the sky }
    Density: Single;
    Color: TVector3;
    SkyFactor: Single;
    { Height fog }
    HeightFalloff, HeightDensity: Single;
    HeightStartColor, HeightEndColor: TVector3;
    HeightStartDist, HeightEndDist: Single;
    function Visible: Boolean;
    function SameAs(const B: TQuakeFog): Boolean;
    function ToString: String;
  end;

  { A player's fog: the one shown now, and the one it changes to }
  TQuakeFogState = record
    Current, From, Wanted: TQuakeFog;
    Time, Duration: Single;
    { Show Fog at once (a spawn: Quake 2's PutClientInServer) }
    procedure Reset(const Fog: TQuakeFog);
    { Change to Fog over Transition seconds (nothing if it is already the
      wanted one) }
    procedure SetWanted(const Fog: TQuakeFog; const Transition: Single);
    procedure Update(const SecondsPassed: Single);
  end;

{ The fog keys of an entity (worldspawn, trigger_fog, its target); Off
  reads the "_off" twins. Missing keys are 0. }
function FogFromEntity(const Ent: TQuakeEntity; const Off: Boolean = False): TQuakeFog;
function LerpFog(const A, B: TQuakeFog; const T: Single): TQuakeFog;
{ The values as 15 numbers (savegames) and back; False if Values is too short }
function FogToValues(const Fog: TQuakeFog): TSingleArray;
function FogFromValues(const Values: array of Single; out Fog: TQuakeFog): Boolean;
{ Copy the fog part (AFFECT_FOG) and / or the height fog part
  (AFFECT_HEIGHTFOG) of Source over Dest }
function MergeFog(const Dest, Source: TQuakeFog; const SpawnFlags: Integer): TQuakeFog;
{ trigger_fog's BLEND: 0 at the trigger's side the movedir points away
  from, 1 at the far side (Quake coordinates) }
function FogBlendFactor(const PlayerOrigin, BoxMin, BoxMax, MoveDir: TVector3): Single;

type
  { The fog drawn over the main viewport: a screen effect reading the
    depth buffer }
  TQuakeFogEffect = class
  private
    FColor, FHeightStartColor, FHeightEndColor, FEye: TSFVec3f;
    FDensity, FSky, FHeightFalloff, FHeightDensity, FHeightStart, FHeightEnd: TSFFloat;
    FInvViewProjection: TSFMatrix4f;
  public
    Node: TScreenEffectNode;
    constructor Create;
    { Fog to draw, the camera's view and projection matrices and its
      position (CGE coordinates); hides the effect when there's no fog }
    procedure Apply(const Fog: TQuakeFog; const ViewMatrix, ProjectionMatrix: TMatrix4;
      const Eye: TVector3);
  end;

implementation

uses
  SysUtils, Math, CastleUtils;

function TQuakeFog.Visible: Boolean;
begin
  Result := (Density > 0) or (HeightDensity > 0);
end;

function TQuakeFog.SameAs(const B: TQuakeFog): Boolean;
begin
  Result := SameValue(Density, B.Density) and TVector3.Equals(Color, B.Color) and
    SameValue(SkyFactor, B.SkyFactor) and SameValue(HeightFalloff, B.HeightFalloff) and
    SameValue(HeightDensity, B.HeightDensity) and
    TVector3.Equals(HeightStartColor, B.HeightStartColor) and
    TVector3.Equals(HeightEndColor, B.HeightEndColor) and
    SameValue(HeightStartDist, B.HeightStartDist) and SameValue(HeightEndDist, B.HeightEndDist);
end;

function TQuakeFog.ToString: String;
begin
  Result := Format('density %.4f color %.2f %.2f %.2f sky %.2f, height fog density %.4f falloff %.3f',
    [Density, Color.X, Color.Y, Color.Z, SkyFactor, HeightDensity, HeightFalloff],
    DefaultFormatSettings);
end;

procedure TQuakeFogState.Reset(const Fog: TQuakeFog);
begin
  Current := Fog;
  From := Fog;
  Wanted := Fog;
  Time := 0;
  Duration := 0;
end;

procedure TQuakeFogState.SetWanted(const Fog: TQuakeFog; const Transition: Single);
begin
  if Fog.SameAs(Wanted) then
    Exit;
  From := Current;
  Wanted := Fog;
  Time := 0;
  Duration := Max(0, Transition);
  if Duration = 0 then
    Current := Wanted;
end;

procedure TQuakeFogState.Update(const SecondsPassed: Single);
begin
  if Time >= Duration then
  begin
    Current := Wanted;
    Exit;
  end;
  Time := Time + SecondsPassed;
  Current := LerpFog(From, Wanted, Min(1, Time / Duration));
end;

function FogFromEntity(const Ent: TQuakeEntity; const Off: Boolean): TQuakeFog;
var
  S: String;
begin
  if Off then
    S := '_off'
  else
    S := '';
  Result.Density := Ent.GetFloat('fog_density' + S, 0);
  Result.Color := Ent.GetVector('fog_color' + S, TVector3.Zero);
  Result.SkyFactor := Ent.GetFloat('fog_sky_factor' + S, 0);
  Result.HeightFalloff := Ent.GetFloat('heightfog_falloff' + S, 0);
  Result.HeightDensity := Ent.GetFloat('heightfog_density' + S, 0);
  Result.HeightStartColor := Ent.GetVector('heightfog_start_color' + S, TVector3.Zero);
  Result.HeightEndColor := Ent.GetVector('heightfog_end_color' + S, TVector3.Zero);
  Result.HeightStartDist := Ent.GetFloat('heightfog_start_dist' + S, 0);
  Result.HeightEndDist := Ent.GetFloat('heightfog_end_dist' + S, 0);
end;

function LerpFog(const A, B: TQuakeFog; const T: Single): TQuakeFog;
begin
  Result.Density := Lerp(T, A.Density, B.Density);
  Result.Color := Lerp(T, A.Color, B.Color);
  Result.SkyFactor := Lerp(T, A.SkyFactor, B.SkyFactor);
  Result.HeightFalloff := Lerp(T, A.HeightFalloff, B.HeightFalloff);
  Result.HeightDensity := Lerp(T, A.HeightDensity, B.HeightDensity);
  Result.HeightStartColor := Lerp(T, A.HeightStartColor, B.HeightStartColor);
  Result.HeightEndColor := Lerp(T, A.HeightEndColor, B.HeightEndColor);
  Result.HeightStartDist := Lerp(T, A.HeightStartDist, B.HeightStartDist);
  Result.HeightEndDist := Lerp(T, A.HeightEndDist, B.HeightEndDist);
end;

function FogToValues(const Fog: TQuakeFog): TSingleArray;
begin
  Result := [Fog.Density, Fog.Color.X, Fog.Color.Y, Fog.Color.Z, Fog.SkyFactor,
    Fog.HeightFalloff, Fog.HeightDensity,
    Fog.HeightStartColor.X, Fog.HeightStartColor.Y, Fog.HeightStartColor.Z,
    Fog.HeightEndColor.X, Fog.HeightEndColor.Y, Fog.HeightEndColor.Z,
    Fog.HeightStartDist, Fog.HeightEndDist];
end;

function FogFromValues(const Values: array of Single; out Fog: TQuakeFog): Boolean;
begin
  Fog := Default(TQuakeFog);
  Result := Length(Values) >= 15;
  if not Result then
    Exit;
  Fog.Density := Values[0];
  Fog.Color := Vector3(Values[1], Values[2], Values[3]);
  Fog.SkyFactor := Values[4];
  Fog.HeightFalloff := Values[5];
  Fog.HeightDensity := Values[6];
  Fog.HeightStartColor := Vector3(Values[7], Values[8], Values[9]);
  Fog.HeightEndColor := Vector3(Values[10], Values[11], Values[12]);
  Fog.HeightStartDist := Values[13];
  Fog.HeightEndDist := Values[14];
end;

function MergeFog(const Dest, Source: TQuakeFog; const SpawnFlags: Integer): TQuakeFog;
begin
  Result := Dest;
  if (SpawnFlags and FOG_AFFECT_FOG) <> 0 then
  begin
    Result.Density := Source.Density;
    Result.Color := Source.Color;
    Result.SkyFactor := Source.SkyFactor;
  end;
  if (SpawnFlags and FOG_AFFECT_HEIGHTFOG) <> 0 then
  begin
    Result.HeightFalloff := Source.HeightFalloff;
    Result.HeightDensity := Source.HeightDensity;
    Result.HeightStartColor := Source.HeightStartColor;
    Result.HeightEndColor := Source.HeightEndColor;
    Result.HeightStartDist := Source.HeightStartDist;
    Result.HeightEndDist := Source.HeightEndDist;
  end;
end;

function FogBlendFactor(const PlayerOrigin, BoxMin, BoxMax, MoveDir: TVector3): Single;
var
  Center, HalfSize, Dir: TVector3;
  Extent, Along: Single;
begin
  if MoveDir.IsZero then
    Exit(1);
  Dir := MoveDir.Normalize;
  Center := (BoxMin + BoxMax) * 0.5;
  HalfSize := (BoxMax - BoxMin) * 0.5;
  { Half the box's size along the direction }
  Extent := Abs(Dir.X) * HalfSize.X + Abs(Dir.Y) * HalfSize.Y + Abs(Dir.Z) * HalfSize.Z;
  if Extent <= 0 then
    Exit(1);
  Along := TVector3.DotProduct(PlayerOrigin - Center, Dir);
  Result := EnsureRange((Along + Extent) / (2 * Extent), 0, 1);
end;

{ TQuakeFogEffect }

constructor TQuakeFogEffect.Create;
var
  Shader: TComposedShaderNode;
  Part: TShaderPartNode;

  function AddFloat(const Name: String): TSFFloat;
  begin
    Result := TSFFloat.Create(Shader, True, Name, 0);
    Shader.AddCustomField(Result);
  end;

  function AddVec3(const Name: String): TSFVec3f;
  begin
    Result := TSFVec3f.Create(Shader, True, Name, TVector3.Zero);
    Shader.AddCustomField(Result);
  end;

begin
  inherited Create;
  Part := TShaderPartNode.Create;
  Part.ShaderType := stFragment;
  { The pixel's world position from its depth (the sky is at the far
    plane), its distance from the eye, then the fog (exp2) and the height
    fog (the density integrated along the view ray, falling off with
    height) mixed over the colour. }
  Part.Contents := Format(
    'uniform vec3 q2fog_color;' + LineEnding +
    'uniform float q2fog_density;' + LineEnding +
    'uniform float q2fog_sky;' + LineEnding +
    'uniform float q2fog_h_falloff;' + LineEnding +
    'uniform float q2fog_h_density;' + LineEnding +
    'uniform vec3 q2fog_h_start_color;' + LineEnding +
    'uniform vec3 q2fog_h_end_color;' + LineEnding +
    'uniform float q2fog_h_start;' + LineEnding +
    'uniform float q2fog_h_end;' + LineEnding +
    'uniform vec3 q2fog_eye;' + LineEnding +
    'uniform mat4 q2fog_inv_view_projection;' + LineEnding +
    'void main(void)' + LineEnding +
    '{' + LineEnding +
    '  ivec2 p = screen_position();' + LineEnding +
    '  vec4 color = screen_get_color(p);' + LineEnding +
    '  float depth = screen_get_depth_fast(p);' + LineEnding +
    '  bool sky = depth >= 0.99999;' + LineEnding +
    '  vec4 ndc = vec4(screenf_01_position * 2.0 - 1.0, depth * 2.0 - 1.0, 1.0);' + LineEnding +
    '  vec4 world = q2fog_inv_view_projection * ndc;' + LineEnding +
    '  vec3 ray = world.xyz / world.w - q2fog_eye;' + LineEnding +
    '  float dist = length(ray);' + LineEnding +
    '  vec3 dir = ray / max(dist, 0.001);' + LineEnding +
    '  if (sky) dist = %0:s;' + LineEnding +
    '  float scale = sky ? q2fog_sky : 1.0;' + LineEnding +
    '  if (q2fog_density > 0.0)' + LineEnding +
    '  {' + LineEnding +
    '    float d = q2fog_density * %1:s * dist;' + LineEnding +
    '    float fog = sky ? q2fog_sky : 1.0 - exp(-d * d);' + LineEnding +
    '    color.rgb = mix(color.rgb, q2fog_color, fog);' + LineEnding +
    '  }' + LineEnding +
    '  if (q2fog_h_density > 0.0)' + LineEnding +
    '  {' + LineEnding +
    '    float b = max(q2fog_h_falloff * %2:s, 0.000001);' + LineEnding +
    '    float rise = dir.y * dist * b;' + LineEnding +
    '    float along = abs(rise) > 0.0001 ? (1.0 - exp(-rise)) / rise : 1.0;' + LineEnding +
    '    float depthAmount = q2fog_h_density * %1:s * dist * exp(-q2fog_eye.y * b) * along;' + LineEnding +
    '    float hfog = (1.0 - exp(-max(depthAmount, 0.0))) * scale;' + LineEnding +
    '    float t = q2fog_h_end > q2fog_h_start ? clamp((dist - q2fog_h_start) / (q2fog_h_end - q2fog_h_start), 0.0, 1.0) : 1.0;' + LineEnding +
    '    color.rgb = mix(color.rgb, mix(q2fog_h_start_color, q2fog_h_end_color, t), hfog);' + LineEnding +
    '  }' + LineEnding +
    '  gl_FragColor = color;' + LineEnding +
    '}',
    [FloatToStrF(FogSkyDistance, ffFixed, 8, 1, DefaultFormatSettings),
     FloatToStrF(FogDensityScale, ffFixed, 8, 8, DefaultFormatSettings),
     FloatToStrF(HeightFogFalloffScale, ffFixed, 8, 8, DefaultFormatSettings)]);
  Shader := TComposedShaderNode.Create;
  Shader.SetParts([Part]);
  FColor := AddVec3('q2fog_color');
  FDensity := AddFloat('q2fog_density');
  FSky := AddFloat('q2fog_sky');
  FHeightFalloff := AddFloat('q2fog_h_falloff');
  FHeightDensity := AddFloat('q2fog_h_density');
  FHeightStartColor := AddVec3('q2fog_h_start_color');
  FHeightEndColor := AddVec3('q2fog_h_end_color');
  FHeightStart := AddFloat('q2fog_h_start');
  FHeightEnd := AddFloat('q2fog_h_end');
  FEye := AddVec3('q2fog_eye');
  FInvViewProjection := TSFMatrix4f.Create(Shader, True, 'q2fog_inv_view_projection', TMatrix4.Identity);
  Shader.AddCustomField(FInvViewProjection);
  Node := TScreenEffectNode.Create;
  Node.SetShaders([Shader]);
  Node.NeedsDepth := True;
  Node.Enabled := False;
end;

procedure TQuakeFogEffect.Apply(const Fog: TQuakeFog; const ViewMatrix, ProjectionMatrix: TMatrix4;
  const Eye: TVector3);
var
  Inv: TMatrix4;
begin
  if Node.Enabled <> Fog.Visible then
    Node.Enabled := Fog.Visible;
  if not Fog.Visible then
    Exit;
  if not (ProjectionMatrix * ViewMatrix).TryInverse(Inv) then
    Exit;
  FInvViewProjection.Send(Inv);
  FEye.Send(Eye);
  FColor.Send(Fog.Color);
  FDensity.Send(Fog.Density);
  FSky.Send(Fog.SkyFactor);
  FHeightFalloff.Send(Fog.HeightFalloff);
  FHeightDensity.Send(Fog.HeightDensity);
  FHeightStartColor.Send(Fog.HeightStartColor);
  FHeightEndColor.Send(Fog.HeightEndColor);
  FHeightStart.Send(Fog.HeightStartDist);
  FHeightEnd.Send(Fog.HeightEndDist);
end;

end.
