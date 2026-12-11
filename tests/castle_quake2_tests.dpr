{ Unit tests for Castle Quake 2's Quake 2 file parsers, using the bundled
  shareware demo PAK. Exit code 0 = all passed. Run from this directory:
    castle-engine compile && ./castle-quake2-tests

  Regenerates data/monsters.castle-transform (from DefaultMonsterDefs) and
  data/sounds.castle-component (from DesignSoundPaths), overwriting edits:
    ./castle-quake2-tests --generate-designs ../data

  With the full game's PAK, checks its monsters' tables against its models:
    ./castle-quake2-tests --retail <path to baseq2/pak0.pak> [<mod pak0.pak>]
  ("auto", "gog" or "steam" instead of the path: an installed Quake II's,
  the remaster's first)

  Also compares autotest screenshots with reference images (used by CI):
    ./castle-quake2-tests --compare reference.png screenshot.png diff.png [max-mean-diff]
  Both images are averaged into 64x36 blocks (robust to tiny camera shifts
  and flicker); exit code 1 when the mean absolute channel difference
  (0..255) is above the limit (default 3). A missing reference is created
  from the screenshot (64x36, the blocks themselves). }
program castle_quake2_tests;

{$apptype console}
{$mode objfpc}{$H+}

uses
  {$ifdef UNIX} CThreads, {$endif}
  SysUtils, Math,
  Classes,
  CastleVectors, CastleLog, CastleImages, CastleClassUtils, CastleComponentSerialize,
  CastleTransform, CastleUriUtils, CastleScene,
  QuakePak, QuakePalette, QuakeBsp, QuakeMd2, QuakeSprite, QuakeLight, QuakeAutoScale, QuakeFog, QuakeWaterView, CastleUtils, QuakeEntities,
  QuakeMonsterTypes, QuakeSound, QuakeSettings, CastleKeysMouse, CastleXmlConfig, QuakeMapReport, QuakeGamepad, QuakeWeaponFrames, QuakeMonsterAttacks, QuakeTrace, QuakeTouch, QuakeRecord, QuakePlayer, QuakeParticles, QuakeWorld, QuakeTurret, QuakeMonsterMoves, QuakeQ1Monsters, QuakeLevel, QuakeBspBuilder, QuakeLevelGen, QuakeMap, QuakeBenchmark, QuakeTick, QuakeWebParams, QuakeInstalls, QuakeInsane, QuakeHud, QuakeNet, QuakeServer, QuakeClient, QuakeClientScene, QuakePMove, QuakeBot, QuakeNetLink, Zipper;

var
  Passed, Failed: Integer;
  RetailPak: String;

procedure Check(const Condition: Boolean; const What: String);
begin
  if Condition then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    Writeln('FAIL: ', What);
  end;
end;

procedure CheckEquals(const Expected, Actual: Int64; const What: String);
begin
  Check(Expected = Actual, Format('%s: expected %d, got %d', [What, Expected, Actual]));
end;

procedure TestPak;
begin
  CheckEquals(1106, Pak.FileCount, 'PAK file count');
  Check(Pak.FileExists('maps/demo1.bsp'), 'maps/demo1.bsp exists');
  Check(Pak.FileExists('MAPS\DEMO1.BSP'), 'lookups are case-insensitive, accept backslashes');
  Check(not Pak.FileExists('maps/base1.bsp'), 'base1 is not in the demo');
end;

procedure TestImages;
var
  Info: TQuakeWalInfo;
  Data: Pointer;
  Size: Cardinal;
  W, H: Integer;
  Pixels: TBytes;
  Pal: TQuakeRGBPalette;
begin
  Check(Palette.HasPalette, 'palette loaded from pics/colormap.pcx');
  Data := Pak.GetData('pics/help.pcx', Size);
  Check(DecodePcx(Data, Size, W, H, Pixels, Pal), 'decode pics/help.pcx');
  CheckEquals(256, W, 'help.pcx width');
  CheckEquals(192, H, 'help.pcx height');
  CheckEquals(W * H, Length(Pixels), 'help.pcx pixel count');
  Check(Palette.LoadWal('e1u1/box1_1', Info), 'load WAL e1u1/box1_1');
  CheckEquals(96, Info.Width, 'box1_1 width');
  CheckEquals(32, Info.Height, 'box1_1 height');
  Check(Palette.HasCachedImage(WalTextureId('e1u1/box1_1')), 'WAL cached for quaketex:');
  Check(not Palette.LoadWal('does/not/exist', Info), 'missing WAL reported');
end;

procedure TestBsp;
var
  Bsp: TQuakeBsp;
  World: TQuakeEntity;
  C: TVector3;
  Cluster, I, Seen: Integer;
  Same: Boolean;
  Pvs, PortalOpen, AreaBits: TBytes;
  Leafs: array[0..63] of Integer;
  LeafCount: Integer;
  Start: TVector3;
begin
  Bsp := TQuakeBsp.Create;
  try
    Check(Bsp.LoadFromPak('maps/demo1.bsp'), 'load demo1.bsp');
    CheckEquals(7905, Bsp.FaceCount, 'demo1 faces');
    CheckEquals(631, Length(Bsp.TexInfos), 'demo1 texinfos');
    CheckEquals(35, Bsp.ModelCount, 'demo1 models');
    CheckEquals(652, Bsp.Entities.Count, 'demo1 entities');
    World := Bsp.FindEntity('worldspawn');
    Check(World <> nil, 'worldspawn present');
    if World <> nil then
      Check(World.GetField('sky') = 'unit1_', 'worldspawn sky = unit1_');
    Check(Bsp.FindEntity('info_player_start') <> nil, 'info_player_start present');
    { Point contents: inside the big pool, and in the air above it }
    Check((Bsp.PointContents(Vector3(319, 680, -300)) and CONTENTS_WATER) <> 0, 'water in the pool');
    Check((Bsp.PointContents(Vector3(319, 680, -200)) and CONTENTS_WATER) = 0, 'no water above the pool');
    { The one ladder brush: x 368..408, y 21..31, z -242..-60 }
    Check(Bsp.PointInLadder(Vector3(388, 26, -221)), 'inside the ladder brush');
    Check(not Bsp.PointInLadder(Vector3(388, 60, -221)), 'in front of the ladder brush');
    Check(not Bsp.PointInLadder(Vector3(388, 26, 0)), 'above the ladder brush');
    { Baked light below the player start }
    Check(Bsp.LightPoint(CgeToQuake(Vector3(128, 46, 320)), C), 'LightPoint finds a lit surface');
    Check((C.X > 0) or (C.Y > 0) or (C.Z > 0), 'LightPoint colour is not black');

    Check(Bsp.ClusterCount > 0, 'demo1 has visibility clusters');
    Cluster := Bsp.PointCluster(Bsp.FindEntity('info_player_start').Origin);
    Check(Cluster >= 0, 'player start is in a cluster');
    Bsp.ClusterPVS(Cluster, Pvs);
    CheckEquals(Bsp.ClusterBytes, Length(Pvs), 'PVS row size');
    Check((Pvs[Cluster shr 3] and (1 shl (Cluster and 7))) <> 0, 'a cluster sees itself');
    Seen := 0;
    for I := 0 to Bsp.ClusterCount - 1 do
      if (Pvs[I shr 3] and (1 shl (I and 7))) <> 0 then
        Inc(Seen);
    Check((Seen > 1) and (Seen < Bsp.ClusterCount), Format('PVS culls clusters (%d of %d seen)', [Seen, Bsp.ClusterCount]));
    Bsp.ClusterPHS(Cluster, PortalOpen);
    Check((PortalOpen[Cluster shr 3] and (1 shl (Cluster and 7))) <> 0, 'a cluster hears itself');
    Same := True;
    I := 0;
    while I < Bsp.ClusterCount do
    begin
      if ((Pvs[I shr 3] and (1 shl (I and 7))) <> 0) and ((PortalOpen[I shr 3] and (1 shl (I and 7))) = 0) then
        Same := False;
      Inc(I);
    end;
    Check(Same, 'PHS contains the PVS');
    CheckEquals(-1, Bsp.PointCluster(Vector3(100000, 0, 0)), 'no cluster outside the map');
    Bsp.ClusterPVS(-1, Pvs);
    Check(Pvs[0] = $FF, 'cluster -1 sees everything');

    CheckEquals(3, Bsp.AreaCount, 'demo1 areas (0 = solid)');
    CheckEquals(2, Bsp.AreaPortalCount, 'demo1 portal states (portal 1)');
    CheckEquals(2, Bsp.LeafArea(Bsp.PointLeaf(Bsp.FindEntity('info_player_start').Origin)), 'player start area');
    PortalOpen := nil;
    SetLength(PortalOpen, Bsp.AreaPortalCount);
    Bsp.FloodAreas(2, PortalOpen, AreaBits);
    CheckEquals(1 shl 2, AreaBits[0], 'closed portal: only area 2 connected');
    PortalOpen[1] := 1;
    Bsp.FloodAreas(2, PortalOpen, AreaBits);
    CheckEquals((1 shl 1) or (1 shl 2), AreaBits[0], 'open portal connects areas 1 and 2');

    Start := Bsp.FindEntity('info_player_start').Origin;
    Check(Bsp.BoxLeafs(Start - Vector3(16, 16, 24), Start + Vector3(16, 16, 32), Leafs, LeafCount) and
      (LeafCount >= 1), 'player box touches leafs');
    Seen := 0;
    for I := 0 to LeafCount - 1 do
      if Leafs[I] = Bsp.PointLeaf(Start) then
        Inc(Seen);
    CheckEquals(1, Seen, 'box leafs include the leaf of its center');
    Check(not Bsp.BoxLeafs(Vector3(-4096, -4096, -4096), Vector3(4096, 4096, 4096), Leafs, LeafCount),
      'whole-map box overflows 64 leafs');
  finally
    Bsp.Free;
  end;
end;

procedure TestMd2;
var
  Mdl: TQuakeMd2;
  Anim: TMd2Anim;
begin
  Mdl := Md2Manager.GetModel('models/monsters/soldier/tris.md2');
  Check(Mdl <> nil, 'load soldier MD2');
  if Mdl = nil then
    Exit;
  CheckEquals(475, Mdl.FrameCount, 'soldier frames');
  Check(Mdl.FindAnim('run', Anim) and (Anim.Count > 1), 'soldier has a run animation');
  Check(Mdl.FindAnim('death', Anim) and (Anim.Count > 1), 'soldier has a death animation');
  Check(Mdl.FindAnim('', Anim) and (Anim.Count = 475), 'empty animation name = all frames');
  Check(not Mdl.FindAnim('nonexistent', Anim), 'unknown animation reported');
  Check(Mdl.SkinId(0) <> '', 'soldier skin found');
  Check(Md2Manager.GetModel('models/does/not/exist.md2') = nil, 'missing MD2 returns nil');
end;

procedure TestSprite;
var
  Sprite: TQuakeSprite;
begin
  Sprite := TQuakeSprite.Create;
  try
    Check(Sprite.LoadFromPak('sprites/s_bfg1.sp2'), 'load s_bfg1.sp2');
    CheckEquals(2, Length(Sprite.Frames), 's_bfg1 frames');
    if Length(Sprite.Frames) > 0 then
    begin
      CheckEquals(48, Sprite.Frames[0].Width, 's_bfg1 frame width');
      Check(Sprite.Frames[0].TextureId = 'sprites/s_bfg1_0.pcx', 's_bfg1 frame texture');
    end;
  finally
    Sprite.Free;
  end;
end;

procedure TestCoordinates;
var
  V: TVector3;
begin
  V := Vector3(1, 2, 3);
  Check(TVector3.Equals(CgeToQuake(QuakeToCge(V)), V), 'Quake <-> CGE coordinates round trip');
  Check(TVector3.Equals(QuakeToCge(Vector3(0, 0, 1)), Vector3(0, 1, 0)), 'Quake up is CGE +Y');
  Check(TVector3.Equals(YawToCgeDir(90), Vector3(0, 0, -1), 0.0001), 'yaw 90 (north) is CGE -Z');
end;

const
  CompareWidth = 64;
  CompareHeight = 36;

type
  TBlockColors = array[0..CompareWidth * CompareHeight - 1] of TVector3;

{ Average colour of each block of the image (a box-filter downscale, so a
  tiny camera shift or flickering texel barely changes the result) }
procedure BlockAverages(const Image: TCastleImage; out Blocks: TBlockColors);
var
  X, Y, BX, BY, I: Integer;
  Counts: array[0..CompareWidth * CompareHeight - 1] of Integer;
  P: PVector3Byte;
begin
  for I := 0 to High(Blocks) do
  begin
    Blocks[I] := TVector3.Zero;
    Counts[I] := 0;
  end;
  for Y := 0 to Image.Height - 1 do
  begin
    BY := Y * CompareHeight div Image.Height;
    for X := 0 to Image.Width - 1 do
    begin
      BX := X * CompareWidth div Image.Width;
      I := BY * CompareWidth + BX;
      P := Image.PixelPtr(X, Y);
      Blocks[I] := Blocks[I] + Vector3(P^.X, P^.Y, P^.Z);
      Inc(Counts[I]);
    end;
  end;
  for I := 0 to High(Blocks) do
    if Counts[I] > 0 then
      Blocks[I] := Blocks[I] / Counts[I];
end;

{ Mean absolute RGB difference (0..255) of the block averages of two images;
  writes the amplified difference as an image. }
function CompareImages(const ReferencePath, ShotPath, DiffPath: String): Single;
var
  Ref, Shot: TCastleImage;
  RefBlocks, ShotBlocks: TBlockColors;
  Diff: TRGBImage;
  I: Integer;
  D: TVector3;
  Sum: Single;
begin
  Shot := LoadImage(ShotPath, [TRGBImage]);
  try
    BlockAverages(Shot, ShotBlocks);
  finally
    Shot.Free;
  end;

  { No reference yet: the shot's blocks become it }
  if not FileExists(ReferencePath) then
  begin
    Diff := TRGBImage.Create(CompareWidth, CompareHeight);
    try
      for I := 0 to High(ShotBlocks) do
        PVector3Byte(Diff.PixelPtr(I mod CompareWidth, I div CompareWidth))^ := Vector3Byte(
          Round(ShotBlocks[I].X), Round(ShotBlocks[I].Y), Round(ShotBlocks[I].Z));
      SaveImage(Diff, ReferencePath);
    finally
      Diff.Free;
    end;
    Writeln('Created reference ', ReferencePath);
    Exit(0);
  end;

  Ref := LoadImage(ReferencePath, [TRGBImage]);
  try
    BlockAverages(Ref, RefBlocks);
  finally
    Ref.Free;
  end;

  Diff := TRGBImage.Create(CompareWidth, CompareHeight);
  try
    Sum := 0;
    for I := 0 to High(RefBlocks) do
    begin
      D := RefBlocks[I] - ShotBlocks[I];
      D := Vector3(Abs(D.X), Abs(D.Y), Abs(D.Z));
      Sum := Sum + D.X + D.Y + D.Z;
      PVector3Byte(Diff.PixelPtr(I mod CompareWidth, I div CompareWidth))^ := Vector3Byte(
        Min(255, Round(D.X * 4)), Min(255, Round(D.Y * 4)), Min(255, Round(D.Z * 4)));
    end;
    if DiffPath <> '' then
      SaveImage(Diff, DiffPath);
  finally
    Diff.Free;
  end;
  Result := Sum / (Length(RefBlocks) * 3);
end;

procedure RunCompare;
var
  MaxDiff, Mean: Single;
begin
  MaxDiff := 3;
  if ParamCount >= 5 then
    MaxDiff := StrToFloatDef(ParamStr(5), MaxDiff);
  Mean := CompareImages(ParamStr(2), ParamStr(3), ParamStr(4));
  Writeln(Format('%s vs %s: mean difference %.2f (limit %.2f)',
    [ParamStr(2), ParamStr(3), Mean, MaxDiff]));
  if Mean > MaxDiff then
    Halt(1);
end;

const
  { Sounds the game code plays by literal path, named in the sounds design }
  DesignSoundPaths: array[0..69] of String = (
    'sound/doors/dr1_end.wav',
    'sound/doors/dr1_mid.wav',
    'sound/doors/dr1_strt.wav',
    'sound/items/airout.wav',
    'sound/items/damage3.wav',
    'sound/items/l_health.wav',
    'sound/items/m_health.wav',
    'sound/items/n_health.wav',
    'sound/items/pkup.wav',
    'sound/items/respawn1.wav',
    'sound/items/s_health.wav',
    'sound/misc/am_pkup.wav',
    'sound/misc/ar1_pkup.wav',
    'sound/misc/ar2_pkup.wav',
    'sound/misc/ar3_pkup.wav',
    'sound/misc/keytry.wav',
    'sound/misc/keyuse.wav',
    'sound/misc/menu1.wav',
    'sound/misc/menu2.wav',
    'sound/misc/menu3.wav',
    'sound/misc/pc_up.wav',
    'sound/misc/power1.wav',
    'sound/misc/power2.wav',
    'sound/misc/secret.wav',
    'sound/misc/talk1.wav',
    'sound/misc/tele1.wav',
    'sound/misc/udeath.wav',
    'sound/misc/w_pkup.wav',
    'sound/misc/windfly.wav',
    'sound/plats/pt1_end.wav',
    'sound/plats/pt1_mid.wav',
    'sound/plats/pt1_strt.wav',
    'sound/player/gasp1.wav',
    'sound/player/land1.wav',
    'sound/player/lava_in.wav',
    'sound/player/male/death1.wav',
    'sound/player/male/fall1.wav',
    'sound/player/male/fall2.wav',
    'sound/player/male/jump1.wav',
    'sound/player/male/pain100_1.wav',
    'sound/player/male/pain25_1.wav',
    'sound/player/male/pain50_1.wav',
    'sound/player/male/pain75_1.wav',
    'sound/player/u_breath1.wav',
    'sound/player/u_breath2.wav',
    'sound/player/watr_in.wav',
    'sound/player/watr_out.wav',
    'sound/player/watr_un.wav',
    'sound/switches/butn2.wav',
    'sound/weapons/bfg__f1y.wav',
    'sound/weapons/bfg__x1b.wav',
    'sound/weapons/blastf1a.wav',
    'sound/weapons/chngnd1a.wav',
    'sound/weapons/chngnu1a.wav',
    'sound/weapons/grenlb1b.wav',
    'sound/weapons/grenlf1a.wav',
    'sound/weapons/hgrena1b.wav',
    'sound/weapons/hgrent1a.wav',
    'sound/weapons/hyprbf1a.wav',
    'sound/weapons/lashit.wav',
    'sound/weapons/machgf1b.wav',
    'sound/weapons/machgf2b.wav',
    'sound/weapons/noammo.wav',
    'sound/weapons/railgf1a.wav',
    'sound/weapons/rocklf1a.wav',
    'sound/weapons/rocklx1a.wav',
    'sound/weapons/shotgf1b.wav',
    'sound/weapons/sshotf1b.wav',
    'sound/world/quake.wav', 'sound/world/brkglas.wav'
  );

{ Readable component name for a sound path: sound/items/pkup.wav -> Items_pkup }
function SoundComponentName(const Path: String): String;
var
  I: Integer;
begin
  Result := Copy(ChangeFileExt(Path, ''), Length('sound/') + 1, MaxInt);
  for I := 1 to Length(Result) do
    if not (Result[I] in ['a'..'z', 'A'..'Z', '0'..'9']) then
      Result[I] := '_';
  Result[1] := UpCase(Result[1]);
end;

procedure GenerateDesigns(const Dir: String);
var
  Owner: TComponent;
  Root: TCastleComponent;
  Sound: TQuakeNamedSound;
  Path: String;
begin
  Owner := TComponent.Create(nil);
  try
    TransformSave(CreateDefaultMonsterTypes(Owner), FilenameToUriSafe(Dir + '/monsters.castle-transform'));
  finally
    Owner.Free;
  end;
  Owner := TComponent.Create(nil);
  try
    Root := TCastleComponent.Create(Owner);
    Root.Name := 'NamedSounds';
    for Path in DesignSoundPaths do
    begin
      Sound := TQuakeNamedSound.Create(Owner);
      Sound.Name := SoundComponentName(Path);
      Sound.Url := 'quakepak:/' + Path;
      Sound.QuakePath := Path;
      Root.AddNonVisualComponent(Sound);
    end;
    ComponentSave(Root, FilenameToUriSafe(Dir + '/sounds.castle-component'));
  finally
    Owner.Free;
  end;
  Writeln('Wrote monsters.castle-transform and sounds.castle-component to ', Dir);
end;

procedure TestDesigns;
var
  I, PreviewCount: Integer;
  Same: Boolean;
  Owner: TComponent;
  Named: TQuakeNamedSound;
  Root: TCastleTransform;
  MonsterType: TQuakeMonsterType;
  TempUrl: String;
begin
  CheckEquals(Length(DefaultMonsterDefs),
    LoadMonsterTypes(FilenameToUriSafe('../data/monsters.castle-transform')), 'monster types in the design');
  CheckEquals(Length(DefaultMonsterDefs), Length(MonsterDefs), 'design adds no unknown monsters');
  Same := True;
  for I := 0 to High(DefaultMonsterDefs) do
    Same := Same and (MonsterDefs[I].ClassName = DefaultMonsterDefs[I].ClassName) and
      (MonsterDefs[I].Model = DefaultMonsterDefs[I].Model) and (MonsterDefs[I].Skin = DefaultMonsterDefs[I].Skin) and
      (MonsterDefs[I].Health = DefaultMonsterDefs[I].Health) and SameValue(MonsterDefs[I].Speed, DefaultMonsterDefs[I].Speed) and
      (MonsterDefs[I].Attack = DefaultMonsterDefs[I].Attack) and (MonsterDefs[I].Damage = DefaultMonsterDefs[I].Damage) and
      SameValue(MonsterDefs[I].AttackRange, DefaultMonsterDefs[I].AttackRange) and
      SameValue(MonsterDefs[I].AttackCooldown, DefaultMonsterDefs[I].AttackCooldown) and
      (MonsterDefs[I].Flying = DefaultMonsterDefs[I].Flying) and (MonsterDefs[I].SoundDir = DefaultMonsterDefs[I].SoundDir) and
      (MonsterDefs[I].PainSound = DefaultMonsterDefs[I].PainSound) and (MonsterDefs[I].AttackSound = DefaultMonsterDefs[I].AttackSound);
  Check(Same, 'monster types design matches DefaultMonsterDefs');

  { As in the editor: every type shows its model }
  PreviewMonsterTypes := True;
  Owner := TComponent.Create(nil);
  try
    TransformLoad(FilenameToUriSafe('../data/monsters.castle-transform'), Owner);
    PreviewCount := 0;
    for I := 0 to Owner.ComponentCount - 1 do
      if (Owner.Components[I] is TQuakeMonsterType) and (TQuakeMonsterType(Owner.Components[I]).Count = 1) then
        Inc(PreviewCount);
    { Not all models are in the demo PAK }
    Check(PreviewCount >= 10, Format('monster type previews (%d)', [PreviewCount]));
  finally
    Owner.Free;
    PreviewMonsterTypes := False;
  end;

  { A design overrides a type by MonsterClass and adds unknown ones }
  Owner := TComponent.Create(nil);
  try
    Root := TCastleTransform.Create(Owner);
    MonsterType := TQuakeMonsterType.Create(Owner);
    MonsterType.Assign(FindMonsterDef('monster_soldier')^);
    MonsterType.Health := 999;
    Root.Add(MonsterType);
    MonsterType := TQuakeMonsterType.Create(Owner);
    MonsterType.MonsterClass := 'Monster_Test';
    MonsterType.Health := 7;
    Root.Add(MonsterType);
    TempUrl := FilenameToUriSafe(GetTempDir + 'castle_quake2_test_monsters.castle-transform');
    TransformSave(Root, TempUrl);
  finally
    Owner.Free;
  end;
  CheckEquals(2, LoadMonsterTypes(TempUrl), 'monster types in the test design');
  DeleteFile(UriToFilenameSafe(TempUrl));
  CheckEquals(999, FindMonsterDef('monster_soldier')^.Health, 'design overrides monster_soldier health');
  Check((FindMonsterDef('monster_test') <> nil) and (FindMonsterDef('monster_test')^.Health = 7),
    'design adds monster_test');

  Check(Sounds.LoadNamedSounds(FilenameToUriSafe('../data/sounds.castle-component')) >= 40, 'named sounds loaded');
  Named := Sounds.NamedSound('SOUND/items/pkup.wav');
  Check((Named <> nil) and (Named.Name = 'Items_pkup'), 'named sound for sound/items/pkup.wav');
  Check(Sounds.SoundFor('sound/items/pkup.wav') = Named, 'playing the path uses the named sound');
  Check(Sounds.SoundFor('sound/misc/does_not_exist.wav') = nil, 'unknown sound');
end;

procedure TestSettings;
var
  S: TQuakeSettings;
  Config: TCastleConfig;
  Path: String;
begin
  CheckEquals(SPAWNFLAG_NOT_EASY, SkillSpawnFlag(0), 'easy removes NOT_EASY entities');
  CheckEquals(SPAWNFLAG_NOT_MEDIUM, SkillSpawnFlag(1), 'medium removes NOT_MEDIUM entities');
  CheckEquals(SPAWNFLAG_NOT_HARD, SkillSpawnFlag(3), 'nightmare uses the hard spawnflag');
  Check(SkillAttackDelay(0) > SkillAttackDelay(1), 'monsters attack less often on easy');
  Check(SkillAttackDelay(3) < SkillAttackDelay(2), 'and most often on nightmare');

  S := TQuakeSettings.Create;
  try
    S.BindKey(qaForward, keyA);
    Check((S.Keys[qaForward] = keyA) and (S.Keys[qaMoveLeft] = keyW), 'binding a used key swaps the keys');
    Check(S.BindPadButton(paUse, gbSouth) and (S.PadButtons[paUse] = gbSouth) and
      (S.PadButtons[paJump] = gbWest), 'binding a used gamepad button swaps the buttons');
    Check(not S.BindPadButton(paJump, gbMenu) and not S.BindPadButton(paJump, gbDPadUp) and
      (S.PadButtons[paJump] = gbWest), 'Menu and D-pad up / down can not be bound');
    Check(S.BindPadButton(paNextWeapon, gbDPadRight), 'D-pad right can be bound');
    S.Skill := 3;
    S.MouseSensitivity := 1.75;
    S.InvertMouse := True;
    S.ViewBob := False;
    S.FieldOfView := 110;
    S.MusicVolume := 30;
    S.InterfaceSize := 3;
    Check(not S.SmoothTextures and SameValue(S.Brightness, DefaultBrightness, 0.001),
      'sharp textures and the default brightness by default');
    Check(S.RenderScale = 100, 'full render scale by default');
    Check(S.DynamicLights = MaxDynamicLights, 'all dynamic lights by default');
    S.DynamicLights := 3;
    Check(not S.AutoRenderScale and (S.ParticleDensity = 100),
      'no auto render scale on the desktop and all particles by default');
    S.AutoRenderScale := True;
    S.ParticleDensity := 25;
    S.SmoothTextures := True;
    S.Brightness := 1.6;
    S.RenderScale := 60;
    Path := GetTempDir + 'castle_quake2_test_settings.xml';
    Config := TCastleConfig.Create(nil);
    try
      Config.LoadFromString('<?xml version="1.0"?><CONFIG></CONFIG>', FilenameToUriSafe(Path));
      S.Save(Config);
      S.ResetToDefaults;
      S.Load(Config);
    finally
      Config.Free;
    end;
    Check((S.Skill = 3) and SameValue(S.MouseSensitivity, 1.75) and S.InvertMouse and not S.ViewBob and
      (S.FieldOfView = 110) and (S.MusicVolume = 30) and (S.SoundVolume = 100),
      'settings survive save / load');
    Check((S.Keys[qaForward] = keyA) and (S.Keys[qaMoveLeft] = keyW) and (S.Keys[qaFire] = keyCtrl),
      'key bindings survive save / load');
    Check(S.InterfaceSize = 3, 'interface size survives save / load');
    Check(S.SmoothTextures and SameValue(S.Brightness, 1.6, 0.001), 'smooth textures and brightness survive save / load');
    Check(S.RenderScale = 60, 'render scale survives save / load');
    Check(S.DynamicLights = 3, 'dynamic lights survive save / load');
    Check(S.AutoRenderScale and (S.ParticleDensity = 25), 'auto render scale and particles survive save / load');
    Check((S.PadButtons[paUse] = gbSouth) and (S.PadButtons[paJump] = gbWest) and
      (S.PadButtons[paNextWeapon] = gbDPadRight) and (S.PadButtons[paCrouch] = gbEast),
      'gamepad bindings survive save / load');
    Check(SameValue(InterfaceScaleFor(0, False), 1) and SameValue(InterfaceScaleFor(0, True), TouchInterfaceScale),
      'auto interface size: normal on desktop, larger on touch screens');
    Check(SameValue(InterfaceScaleFor(2, True), 1) and (InterfaceScaleFor(4, False) > InterfaceScaleFor(3, False)) and
      (InterfaceScaleFor(1, False) < 1), 'chosen interface sizes ignore the device');
  finally
    S.Free;
  end;
end;

procedure TestSounds;
var
  Root: TCastleRootTransform;
  Pos: TVector3;
begin
  { Quake 2 attenuation: full volume up to 80 units, then 1 - d * dist_mult,
    dist_mult = 0.0005 * attenuation (0.001 * 3 for ATTN_STATIC) }
  Check(SameValue(Sounds.SpatialSound('sound/items/pkup.wav', ATTN_NORM).MaxDistance, 2080, 0.01), 'ATTN_NORM silent at 2080 units');
  Check(SameValue(Sounds.SpatialSound('sound/items/pkup.wav', ATTN_IDLE).MaxDistance, 1080, 0.01), 'ATTN_IDLE silent at 1080 units');
  Check(SameValue(Sounds.SpatialSound('sound/items/pkup.wav', ATTN_STATIC).MaxDistance, 80 + 1000 / 3, 0.01), 'ATTN_STATIC silent at 413 units');
  Check(SameValue(Sounds.SpatialSound('sound/items/pkup.wav', ATTN_NORM).ReferenceDistance, 80), 'full volume within 80 units');

  { Loop mixer: one voice per distinct sound, at its loudest emitter;
    emitters beyond loop attenuation (413 units) are silent }
  Root := TCastleRootTransform.Create(nil);
  try
    Sounds.WorldParent := Root;
    Sounds.BeginLoops(TVector3.Zero);
    Sounds.AddLoop('sound/world/amb7.wav', Vector3(300, 0, 0));
    Sounds.AddLoop('sound/world/amb7.wav', Vector3(0, 0, 100));
    Sounds.AddLoop('sound/world/amb8.wav', Vector3(1000, 0, 0));
    Sounds.EndLoops;
    CheckEquals(1, Sounds.PlayingLoopCount, 'one loop voice for two emitters, none out of range');
    Check(Sounds.LoopPosition('sound/world/amb7.wav', Pos) and TVector3.Equals(Pos, Vector3(0, 0, 100)),
      'loop voice plays at the loudest (nearest) emitter');
    Sounds.BeginLoops(Vector3(1000, 0, 0));
    Sounds.AddLoop('sound/world/amb7.wav', Vector3(300, 0, 0));
    Sounds.AddLoop('sound/world/amb8.wav', Vector3(1000, 0, 0));
    Sounds.EndLoops;
    Check(not Sounds.LoopPosition('sound/world/amb7.wav', Pos) and Sounds.LoopPosition('sound/world/amb8.wav', Pos),
      'loops follow the listener');
    Sounds.BeginLoops(TVector3.Zero);
    Sounds.EndLoops;
    CheckEquals(0, Sounds.PlayingLoopCount, 'loops stop when nothing requests them');
    Sounds.ClearLoops;
  finally
    Sounds.WorldParent := nil;
    Root.Free;
  end;
end;

procedure TestMapReport;
var
  NoteText: String;
begin
  Check(ClassSupport('monster_soldier', NoteText) = csSupported, 'soldiers are fully supported');
  Check(ClassSupport('weapon_railgun', NoteText) = csSupported, 'items are supported');
  Check(ClassSupport('func_group', NoteText) = csSupported, 'func_group is merged into the world');
  Check((ClassSupport('func_plat2', NoteText) = csSupported) and (ClassSupport('hint_path', NoteText) = csSupported) and
    (ClassSupport('target_anger', NoteText) = csSupported), 'Ground Zero''s plat2, hint paths and targets are supported');
  Check(ClassSupport('monster_medic', NoteText) = csSupported, 'the medic is supported (revive, attack and move tables)');
  Check(ClassSupport('monster_jorg', NoteText) = csSupported, 'Jorg is supported');
  Check(ClassSupport('func_force_wall', NoteText) = csPartial, 'unknown func_ brushes are drawn (partial)');
  Check(ClassSupport('func_conveyor', NoteText) = csSupported, 'func_conveyor moves the player by its contents');
  Check(ClassSupport('misc_viper', NoteText) = csSupported, 'misc_viper flies its path');
  Check(ClassSupport('trigger_elevator', NoteText) = csSupported, 'trigger_elevator sends its train to the pathtarget of its user');
  Check(ClassSupport('func_door_secret2', NoteText) = csSupported, 'func_door_secret2 (mission pack / remaster) is a secret door');
  Check(ClassSupport('dynamic_light', NoteText) = csSupported, 'the remaster''s dynamic_light is a run-time light');
  Check((ClassSupport('target_poi', NoteText) = csSupported) and (ClassSupport('info_landmark', NoteText) = csSupported) and
    (ClassSupport('turret_invisible_brain', NoteText) = csSupported), 'the remaster''s target_poi, info_landmark and turret brain');
  { info_landmark: 64 east of a landmark facing north (90) is 64 to its
    right (-y in its frame); at a landmark facing west (180) in the next
    map that is 64 north of it }
  Check(TVector3.Equals(LandmarkLocal(Vector3(164, 0, 10), Vector3(100, 0, 0), 90), Vector3(0, -64, 10), 0.001) and
    TVector3.Equals(LandmarkWorld(Vector3(0, -64, 10), Vector3(0, 500, 0), 180), Vector3(0, 564, 10), 0.001),
    'info_landmark keeps the place relative to the landmark, turned with it');
  Check(ClassSupport('turret_breach', NoteText) = csSupported, 'turret_breach turns and fires');
  Check(ClassSupport('turret_driver', NoteText) = csSupported, 'turret_driver aims its breach');
  Check(ClassSupport('misc_actor', NoteText) = csUnsupported, 'misc_actor is unsupported');
  Check(ClassSupport('target_string', NoteText) = csSupported, 'target_string writes its target_characters');
end;

type
  { Records what the gun asks the world to do }
  TGunProbe = class
    Gun: TQuakeGun;
    AmmoLeft: Integer;
    Events: array of TGunEvent;
    Times: array of Single;
    Shots: array of Integer;
    procedure OnEvent(const Event: TGunEvent);
    function OnAmmo(const Slot: Integer): Integer;
    function Count(const Event: TGunEvent): Integer;
    function FirstTime(const Event: TGunEvent): Single;
    { Run for Seconds in 0.01 s steps, holding fire if Hold }
    procedure Run(const Seconds: Single; const Hold: Boolean);
  end;

procedure TGunProbe.OnEvent(const Event: TGunEvent);
begin
  SetLength(Events, Length(Events) + 1);
  Events[High(Events)] := Event;
  SetLength(Times, Length(Times) + 1);
  Times[High(Times)] := Gun.Time;
  SetLength(Shots, Length(Shots) + 1);
  Shots[High(Shots)] := Gun.Shots;
  if Event = geFire then
    Dec(AmmoLeft, Gun.Shots);
end;

function TGunProbe.OnAmmo(const Slot: Integer): Integer;
begin
  Result := AmmoLeft;
end;

function TGunProbe.Count(const Event: TGunEvent): Integer;
var
  E: TGunEvent;
begin
  Result := 0;
  for E in Events do
    if E = Event then
      Inc(Result);
end;

function TGunProbe.FirstTime(const Event: TGunEvent): Single;
var
  I: Integer;
begin
  for I := 0 to High(Events) do
    if Events[I] = Event then
      Exit(Times[I]);
  Result := -1;
end;

procedure TGunProbe.Run(const Seconds: Single; const Hold: Boolean);
var
  I: Integer;
  WasHeld: Boolean;
begin
  WasHeld := Gun.Attack;
  for I := 1 to Round(Seconds / 0.01) do
  begin
    { Like TQuakeWorld: a new press is latched and thinks at once }
    if Hold and not WasHeld then
      Gun.AttackLatched := True;
    Gun.Attack := Hold;
    WasHeld := Hold;
    Gun.Update(0.01);
  end;
end;

{ Fresh gun with Slot ready and Ammo shots }
function NewProbe(const Slot, Ammo: Integer): TGunProbe;
begin
  Result := TGunProbe.Create;
  Result.Gun := TQuakeGun.Create;
  Result.Gun.RandomPauses := False;
  Result.Gun.OnEvent := @Result.OnEvent;
  Result.Gun.OnAmmo := @Result.OnAmmo;
  Result.AmmoLeft := Ammo;
  Result.Gun.Reset(Slot, False);
end;

procedure FreeProbe(var P: TGunProbe);
begin
  P.Gun.Free;
  FreeAndNil(P);
end;

procedure TestGun;
var
  P: TGunProbe;
  I: Integer;
  T: Single;
begin
  { Weapon_Generic timing: the blaster refires every 0.5 s, the shot leaves
    on the press, not on the next frame }
  P := NewProbe(1, MaxInt);
  P.Run(1.95, True);
  CheckEquals(4, P.Count(geFire), 'blaster held 1.95 s fires 4 bolts (0.5 s refire)');
  Check(SameValue(P.FirstTime(geFire), 0.01, 0.001), 'the first shot leaves on the press');
  FreeProbe(P);
  P := NewProbe(2, MaxInt);
  P.Run(2.35, True);
  CheckEquals(2, P.Count(geFire), 'shotgun refires after its 1.2 s of frames');
  FreeProbe(P);
  P := NewProbe(4, MaxInt);
  P.Run(0.95, True);
  CheckEquals(10, P.Count(geFire), 'machinegun fires every frame (frames 4 / 5) while held');
  FreeProbe(P);
  { Machinegun tap: one bullet, then back to ready }
  P := NewProbe(4, MaxInt);
  P.Run(0.01, True);
  P.Run(0.5, False);
  Check((P.Count(geFire) = 1) and (P.Gun.State = gsReady), 'machinegun tap fires one bullet');
  FreeProbe(P);
  { Chaingun spin up: 1, 1, 1, 1, then 2 a frame, then 3 }
  P := NewProbe(5, 1000);
  P.Run(1.995, True);
  Check((Length(P.Shots) > 0) and (P.Events[0] = geChaingunUp), 'chaingun spin-up sound first');
  I := 0;
  T := 0;
  for I := 0 to High(P.Events) do
    if P.Events[I] = geFire then
      T := T + P.Shots[I];
  CheckEquals(47, Round(T), 'chaingun fires 47 bullets in 2 s (Chaingun_Fire spin-up)');
  Check(P.Gun.LoopSound <> '', 'chaingun spinning has a loop sound');
  P.Run(1.5, False);
  Check((P.Gun.State = gsReady) and (P.Gun.LoopSound = '') and (P.Count(geChaingunDown) = 1),
    'released chaingun spins down to ready');
  FreeProbe(P);
  { BFG: flash on the press, the ball 0.8 s later }
  P := NewProbe(10, 1);
  P.Run(1.0, True);
  Check((P.Count(geBfgFlash) = 1) and (P.Count(geFire) = 1) and
    SameValue(P.FirstTime(geFire) - P.FirstTime(geBfgFlash), 0.8, 0.02), 'BFG ball leaves 0.8 s after the flash');
  FreeProbe(P);
  { Switching: blaster put away (3 frames) then the shotgun raised (7) }
  P := NewProbe(1, MaxInt);
  P.Gun.Select(2);
  P.Run(0.45, False);
  Check((P.Count(geChangeWeapon) = 1) and (P.Gun.Slot = 2) and (P.Gun.State = gsActivating),
    'blaster put away after 0.4 s of frames');
  P.Run(0.8, False);
  Check(P.Gun.State = gsReady, 'shotgun raised and ready');
  P.Run(0.5, True);
  CheckEquals(1, P.Count(geFire), 'raised shotgun fires');
  FreeProbe(P);
  { No ammo: one click a second }
  P := NewProbe(2, 0);
  P.Run(1.55, True);
  Check((P.Count(geNoAmmo) = 2) and (P.Count(geFire) = 0), 'no ammo clicks once a second');
  FreeProbe(P);
  { Hand grenade tap: pin on frame 5, thrown on frame 12 with ~3.1 s fuse }
  P := NewProbe(HandGrenadeSlot, 5);
  P.Run(0.01, True);
  P.Run(1.5, False);
  Check((P.Count(geGrenadePin) = 1) and (P.Count(geGrenadeThrow) = 1) and (P.Gun.Fuse > 3.0) and
    (P.Gun.Fuse < 3.2), 'hand grenade thrown with a full fuse');
  FreeProbe(P);
  { Held: the fuse runs down and it goes off in the hand }
  P := NewProbe(HandGrenadeSlot, 5);
  P.Run(5.0, True);
  Check((P.Count(geGrenadeBlowUp) = 1) and (P.Count(geGrenadeThrow) = 0) and
    SameValue(P.FirstTime(geGrenadeBlowUp), 1.1 + 3.2, 0.05),
    'held hand grenade blows up 3.2 s after the throw frame (4.3 s after the press)');
  FreeProbe(P);

  { The Reckoning: the ion ripper refires every 0.3 s (Weapon_Generic 5, 7) }
  P := NewProbe(IonRipperSlot, MaxInt);
  P.Run(1.95, True);
  CheckEquals(7, P.Count(geFire), 'ion ripper held 1.95 s fires 7 times (0.3 s refire)');
  FreeProbe(P);
  { The phalanx: two balls 0.1 s apart (frames 7 and 8), a pair every 1.6 s }
  P := NewProbe(PhalanxSlot, MaxInt);
  P.Run(3.25, True);
  Check((P.Count(geFire) = 4) and (Length(P.Times) >= 2) and SameValue(P.Times[1] - P.Times[0], 0.1, 0.02),
    'phalanx fires pairs 0.1 s apart, 1.6 s between pairs');
  FreeProbe(P);
  { DualFire: frames at 20 Hz, the blaster refires every 0.25 s }
  P := NewProbe(1, MaxInt);
  P.Gun.Haste := True;
  P.Run(1.95, True);
  CheckEquals(8, P.Count(geFire), 'DualFire blaster held 1.95 s fires 8 bolts');
  FreeProbe(P);
  { Traps never go off in the hand; released, one is thrown }
  P := NewProbe(TrapSlot, 5);
  P.Run(6.0, True);
  Check((P.Count(geGrenadeBlowUp) = 0) and (P.Count(geGrenadeThrow) = 0) and
    (P.Gun.LoopSound = 'sound/weapons/traploop.wav'), 'a held trap waits in the hand (traploop)');
  P.Run(1.5, False);
  Check((P.Count(geGrenadeThrow) = 1) and (P.Gun.Fuse = 0), 'a released trap is thrown at full speed');
  FreeProbe(P);
  { Ground Zero's tesla (Throw_Generic): held on frame 1, never going off,
    thrown on release, idle again (9..32) a second later }
  P := NewProbe(TeslaSlot, 5);
  P.Run(4.0, True);
  Check((P.Count(geGrenadeBlowUp) = 0) and (P.Count(geGrenadeThrow) = 0) and (P.Gun.Frame = 1),
    'a held tesla waits on frame 1');
  P.Run(1.5, False);
  Check((P.Count(geGrenadeThrow) = 1) and (P.Gun.Fuse = 0) and (P.Gun.State = gsReady) and (P.Gun.Frame >= 9),
    'a released tesla is thrown at full speed, then the gun idles');
  FreeProbe(P);
end;

procedure TestReckoningItems;
begin
  Check((FindItemDef('weapon_boomer') <> nil) and (FindItemDef('weapon_boomer')^.Weapon = IonRipperSlot) and
    (WeaponDefs[IonRipperSlot].AmmoType = atCells) and (WeaponDefs[IonRipperSlot].AmmoPerShot = 2),
    'weapon_boomer gives the ion ripper (2 cells a shot)');
  Check((FindItemDef('weapon_phalanx') <> nil) and (FindItemDef('weapon_phalanx')^.AmmoType = atMagSlugs) and
    (FindItemDef('ammo_magslug')^.Amount = 10), 'weapon_phalanx uses mag slugs (10 a box)');
  Check((FindItemDef('ammo_trap') <> nil) and (FindItemDef('ammo_trap')^.Weapon = TrapSlot) and
    (FindItemDef('item_quadfire')^.Param = POWERUP_QUADFIRE), 'ammo_trap is the trap weapon; item_quadfire is DualFire');
  Check((MonsterMass('monster_soldier_light') = 100) and (MonsterMass('monster_tank_commander') = 500) and
    (MonsterMass('monster_gladb') = 350) and (MonsterMass('monster_gladiator') = 400) and
    (MonsterMass('monster_kamikaze') = 200), 'monster masses by class prefix (traps take under 400)');
end;

{ Ground Zero's weapons and items: their slots, ammo, gun frames }
procedure TestRogueItems;
var
  D: TGunFrameDef;
begin
  Check((FindItemDef('weapon_etf_rifle')^.Weapon = EtfRifleSlot) and (WeaponDefs[EtfRifleSlot].AmmoType = atFlechettes) and
    (FindItemDef('ammo_flechettes')^.Amount = 50) and (FindItemDef('weapon_proxlauncher')^.AmmoType = atProx) and
    (WeaponDefs[PlasmaBeamSlot].AmmoPerShot = 2) and (WeaponDefs[ChainfistSlot].AmmoType = atNone),
    'Ground Zero''s weapons: ETF rifle flechettes, prox launcher, plasma beam 2 cells, chainfist no ammo');
  D := GunFrameDef(ChainfistSlot);
  Check((D.FireLast = 32) and (D.IdleLast = 57) and (Length(D.FireFrames) = 7), 'Weapon_ChainFist frames');
  D := GunFrameDef(EtfRifleSlot);
  Check((D.ActivateLast = 4) and (D.FireLast = 7) and (D.DeactivateLast = 41), 'Weapon_ETF_Rifle frames');
  D := GunFrameDef(PlasmaBeamSlot);
  Check((D.ActivateLast = 8) and (D.FireLast = 12) and (Length(D.FireFrames) = 4), 'Weapon_Heatbeam frames');
  Check((FindItemDef('item_double')^.Param = POWERUP_DOUBLE) and (FindItemDef('item_double')^.Amount = 30) and
    (FindItemDef('item_ir_goggles')^.Amount = 60) and (FindItemDef('item_sphere_defender')^.Amount = 30),
    'double damage 30 s, IR goggles 60 s, the defender sphere 30 s');
  Check((FindItemDef('ammo_tesla')^.Weapon = TeslaSlot) and (FindItemDef('ammo_tesla')^.Amount = 5) and
    (WeaponDefs[TeslaSlot].AmmoType = atTesla) and (GunFrameDef(TeslaSlot).IdleLast = 32),
    'ammo_tesla gives the tesla and 5 mines; idle frames 9 .. 32');
end;

type
  TAttackProbe = class
    Attack: TMonsterAttack;
    Times: array of Single;
    Damage: Integer;
    Clock: Single;
    procedure OnFire(const ShotIndex: Integer);
    procedure Run(const Seq: TMonsterAttackSeq; const CanSee: Boolean);
  end;

procedure TAttackProbe.OnFire(const ShotIndex: Integer);
begin
  SetLength(Times, Length(Times) + 1);
  Times[High(Times)] := Clock;
  Damage := Damage + Attack.ShotDamage(ShotIndex);
end;

procedure TAttackProbe.Run(const Seq: TMonsterAttackSeq; const CanSee: Boolean);
begin
  Times := nil;
  Damage := 0;
  Clock := 0;
  Attack.Start(Seq, CanSee);
  while Attack.Active and (Clock < 30) do
  begin
    Clock := Clock + 0.01;
    Attack.Update(0.01, CanSee);
  end;
end;

{ Base of an MD2 frame name: attak203 -> attak2, att_c4 -> att_c }
function FrameBase(const N: String): String;
var
  Digits: Integer;
begin
  Digits := 0;
  while (Digits < Length(N)) and (N[Length(N) - Digits] in ['0'..'9']) do
    Inc(Digits);
  if Digits >= 3 then
    Result := Copy(N, 1, Length(N) - 2)
  else
    Result := Copy(N, 1, Length(N) - Digits);
end;

procedure TestMonsterAttacks;
const
  MonsterClasses: array[0..8] of String = ('monster_soldier_light', 'monster_soldier', 'monster_soldier_ss',
    'monster_infantry', 'monster_gunner', 'monster_berserk', 'monster_flyer', 'monster_parasite',
    'monster_tank');
var
  C: String;
  Seqs: TMonsterAttackSeqs;
  Seq: TMonsterAttackSeq;
  Mdl: TQuakeMd2;
  First, I: Integer;
  AllMatch: Boolean;
  P: TAttackProbe;
begin
  { Every sequence lies on the model frames of one Quake 2 animation }
  AllMatch := True;
  for C in MonsterClasses do
  begin
    Seqs := MonsterAttackSeqs(C);
    Mdl := Md2Manager.GetModel(FindMonsterDef(C)^.Model);
    if (Length(Seqs) = 0) or (Mdl = nil) then
    begin
      AllMatch := False;
      Writeln('  no attack table or model for ', C);
      Continue;
    end;
    for Seq in Seqs do
    begin
      First := Mdl.FrameNames.IndexOf(Seq.FirstFrame);
      if (First < 0) or (First + Seq.Count > Mdl.FrameCount) then
      begin
        AllMatch := False;
        Writeln('  ', C, ': frame ', Seq.FirstFrame, ' missing');
        Continue;
      end;
      for I := First to First + Seq.Count - 1 do
        if FrameBase(Mdl.FrameNames[I]) <> FrameBase(Seq.FirstFrame) then
        begin
          AllMatch := False;
          Writeln('  ', C, ': ', Seq.FirstFrame, ' + ', Seq.Count, ' runs into ', Mdl.FrameNames[I]);
          Break;
        end;
    end;
  end;
  Check(AllMatch, 'monster attack sequences match the demo models frame names');
  CheckEquals(0, Length(MonsterAttackSeqs('monster_kamikaze')), 'monsters without a table use the generic attack');
  Check((Length(MonsterAttackSeqs('monster_gekk')) = 4) and (MonsterAttackSeqs('monster_soldier_ripper')[0].Kind = akRipper) and
    (MonsterAttackSeqs('monster_boss5')[1].Kind = akHeatRocket) and (MonsterAttackSeqs('monster_gladb')[0].Kind = akPlasma) and
    (MonsterAttackSeqs('monster_chick_heat')[0].Kind = akHeatRocket), 'The Reckoning''s monsters: their own weapons on their base tables');
  CheckEquals(3, Length(MonsterAttackSeqs('monster_tank_commander')), 'the tank commander uses the tank''s attacks');
  { Weighted choice: makron_attack 30 % BFG, 30 % hyperblaster, 40 % railgun }
  Seqs := MonsterAttackSeqs('monster_makron');
  CheckEquals(0, ChooseAttackSeq(Seqs, 500, 0.29), 'Makron: BFG below 0.3');
  CheckEquals(1, ChooseAttackSeq(Seqs, 500, 0.59), 'Makron: hyperblaster below 0.6');
  CheckEquals(2, ChooseAttackSeq(Seqs, 500, 0.61), 'Makron: railgun above 0.6');
  CheckEquals(0, ChooseAttackSeq(MonsterAttackSeqs('monster_supertank'), 100, 0.99), 'supertank: chaingun within 160');
  Check(Abs(SweepYaw(4) - 80) < 0.01, 'Makron hyperblaster sweep starts 80 degrees off');

  { Range choice like the Quake 2 attack functions }
  Seqs := MonsterAttackSeqs('monster_infantry');
  CheckEquals(1, ChooseAttackSeq(Seqs, 50, 0.3), 'infantry swings its gun in melee range');
  CheckEquals(0, ChooseAttackSeq(Seqs, 400, 0.9), 'infantry fires its machinegun further away');
  Seqs := MonsterAttackSeqs('monster_gunner');
  CheckEquals(1, ChooseAttackSeq(Seqs, 50, 0.0), 'gunner uses the chaingun in melee range');
  Seqs := MonsterAttackSeqs('monster_flyer');
  CheckEquals(1, ChooseAttackSeq(Seqs, 50, 0.0), 'flyer slashes in melee range');
  CheckEquals(0, ChooseAttackSeq(Seqs, 400, 0.9), 'flyer shoots further away');
  { tank_attack: rockets only beyond 250 }
  Seqs := MonsterAttackSeqs('monster_tank');
  Check((ChooseAttackSeq(Seqs, 200, 0.5) <> 1) and (ChooseAttackSeq(Seqs, 100, 0.99) <> 1) and
    (ChooseAttackSeq(Seqs, 50, 0.6) <> 1), 'tank fires no rockets within 250 units');
  CheckEquals(1, ChooseAttackSeq(Seqs, 400, 0.5), 'tank fires rockets further away');

  P := TAttackProbe.Create;
  P.Attack := TMonsterAttack.Create;
  P.Attack.OnFire := @P.OnFire;
  try
    { Soldier attack1: one shot on its third frame, 1.2 s long }
    P.Run(MonsterAttackSeqs('monster_soldier_light')[0], True);
    Check((Length(P.Times) = 1) and SameValue(P.Times[0], 0.2, 0.011) and SameValue(P.Clock, 0.9, 0.02),
      'light soldier fires on attak103, then skips the cocking frames (0.9 s)');
    P.Run(MonsterAttackSeqs('monster_soldier')[0], True);
    Check((Length(P.Times) = 1) and SameValue(P.Clock, 1.2, 0.02), 'shotgun soldier: attack1 takes 1.2 s');
    { soldier_attack1_refire1: in melee range, fire again every 0.5 s }
    P.Attack.Melee := True;
    P.Run(MonsterAttackSeqs('monster_soldier_light')[0], True);
    P.Attack.Melee := False;
    Check((Length(P.Times) > 10) and SameValue(P.Times[1] - P.Times[0], 0.5, 0.011),
      'light soldier refires every 0.5 s in melee range');
    { Flyer melee: slashes on attak109 and attak114, 2.1 s; in melee
      range it keeps slashing (80 % a loop) }
    P.Run(MonsterAttackSeqs('monster_flyer')[1], True);
    Check((Length(P.Times) = 2) and SameValue(P.Times[0], 0.8, 0.011) and SameValue(P.Times[1], 1.3, 0.011) and
      SameValue(P.Clock, 2.1, 0.02), 'flyer slashes left and right once out of melee range');
    P.Attack.Melee := True;
    RandSeed := 1;
    P.Run(MonsterAttackSeqs('monster_flyer')[1], True);
    P.Attack.Melee := False;
    Check(Length(P.Times) > 2, 'flyer keeps slashing in melee range');
    { Machinegun soldier: only attack4 (+ attack3 for dodges, never chosen by range) }
    Seqs := MonsterAttackSeqs('monster_soldier_ss');
    Check((Length(Seqs) = 2) and (Seqs[0].FirstFrame = 'attak401') and (ChooseAttackSeq(Seqs, 400, 0.99) = 0) and
      (ChooseAttackSeq(Seqs, 40, 0.99) = 0), 'machinegun soldier attacks with attack4 only');
    { attack3 (duck and shoot): crouched, refires while the dodge pause lasts }
    Seqs := MonsterAttackSeqs('monster_soldier_light');
    P.Attack.PauseLeft := 1.0;
    P.Run(Seqs[High(Seqs)], True);
    Check((Seqs[High(Seqs)].Use = auDodge) and (Length(P.Times) = 2) and SameValue(P.Times[1], 0.6, 0.011),
      'duck-and-shoot fires twice in a 1 s dodge pause');
    P.Attack.Start(Seqs[High(Seqs)]);
    P.Attack.Update(0.25, True);
    Check(P.Attack.Ducked, 'crouched while shooting from the duck');
    { Tank machinegun: 19 bullets of 20 from attak406 }
    P.Run(MonsterAttackSeqs('monster_tank')[2], True);
    Check((Length(P.Times) = 19) and (P.Damage = 380) and SameValue(P.Times[0], 0.5, 0.011),
      'tank machinegun fires 19 bullets of 20');
    { Machinegun soldier: burst holding the frame, not when it lost sight }
    P.Run(MonsterAttackSeqs('monster_soldier_ss')[0], True);
    Check((Length(P.Times) >= 4) and (Length(P.Times) <= 11), 'machinegun soldier fires a 4 .. 11 bullet burst');
    P.Run(MonsterAttackSeqs('monster_soldier_ss')[0], False);
    CheckEquals(1, Length(P.Times), 'no burst without sight of the player');
    { Gunner grenades: four, 0.3 s apart }
    P.Run(MonsterAttackSeqs('monster_gunner')[0], True);
    Check((Length(P.Times) = 4) and SameValue(P.Times[0], 0.4, 0.011) and SameValue(P.Times[3], 1.3, 0.011),
      'gunner launches four grenades on attak105 .. 114');
    { Parasite drain: 5, then 2 a frame, 11 times }
    P.Run(MonsterAttackSeqs('monster_parasite')[0], True);
    Check((Length(P.Times) = 11) and (P.Damage = 25), 'parasite drains 5 then 2 a frame (25)');
    { Tank rockets: three, 0.3 s apart, after leaning in for 2.1 s }
    P.Run(MonsterAttackSeqs('monster_tank')[1], True);
    Check((Length(P.Times) = 3) and SameValue(P.Times[0], 2.1, 0.011), 'tank fires three rockets after 2.1 s');
  finally
    P.Attack.Free;
    P.Free;
  end;
end;

procedure TestTrace;
const
  Mins: TVector3 = (X: -16; Y: -16; Z: -24);
  Maxs: TVector3 = (X: 16; Y: 16; Z: 32);
var
  Bsp: TQuakeBsp;
  Col: TQuakeCollision;
  Start, Floor: TVector3;
  T, Down: TQuakeTrace;
  I, Walls: Integer;
  Dirs: array[0..3] of TVector3;
  AllFree: Boolean;
begin
  Bsp := TQuakeBsp.Create;
  try
    if not Bsp.LoadFromPak('maps/demo1.bsp') then
    begin
      Check(False, 'load demo1 for traces');
      Exit;
    end;
    Check(Length(Bsp.Brushes) > 0, 'brushes loaded for collision');
    Col := TQuakeCollision.Create(Bsp);
    try
      { Player start: free, standing on a walkable floor }
      Start := Bsp.FindEntity('info_player_start').Origin;
      T := Col.BoxTrace(Start, Start, Mins, Maxs, 0, MASK_PLAYERSOLID);
      Check(not T.StartSolid, 'player box at the start is free');
      Down := Col.BoxTrace(Start, Start - Vector3(0, 0, 1000), Mins, Maxs, 0, MASK_PLAYERSOLID);
      Check((Down.Fraction < 1) and (Down.Normal.Z > 0.7) and not Down.StartSolid, 'trace down hits a walkable floor');
      Floor := Down.EndPos;
      Check(not Col.BoxTrace(Floor, Floor, Mins, Maxs, 0, MASK_PLAYERSOLID).StartSolid,
        'the end of a trace is a free position');
      Check(Col.BoxTrace(Floor, Floor - Vector3(0, 0, 0.25), Mins, Maxs, 0, MASK_PLAYERSOLID).Fraction < 1,
        'standing on it: 0.25 units down hits the ground (PM_CatagorizePosition)');
      { Walls all around within 4096 units, never passed through }
      Dirs[0] := Vector3(1, 0, 0);
      Dirs[1] := Vector3(-1, 0, 0);
      Dirs[2] := Vector3(0, 1, 0);
      Dirs[3] := Vector3(0, -1, 0);
      Walls := 0;
      AllFree := True;
      for I := 0 to 3 do
      begin
        T := Col.BoxTrace(Floor + Vector3(0, 0, 4), Floor + Vector3(0, 0, 4) + Dirs[I] * 4096, Mins, Maxs, 0,
          MASK_PLAYERSOLID);
        if (T.Fraction < 1) and (Abs(T.Normal.Z) < 0.7) then
          Inc(Walls);
        if Col.BoxTrace(T.EndPos, T.EndPos, Mins, Maxs, 0, MASK_PLAYERSOLID).StartSolid then
          AllFree := False;
      end;
      CheckEquals(4, Walls, 'horizontal traces stop at walls');
      Check(AllFree, 'traces stop in front of walls (DIST_EPSILON), not inside');
      { A point trace through the floor stops at it }
      T := Col.BoxTrace(Start, Start - Vector3(0, 0, 1000), TVector3.Zero, TVector3.Zero, 0, MASK_PLAYERSOLID);
      Check((T.Fraction < 1) and (T.EndPos.Z < Floor.Z) and (T.EndPos.Z > Floor.Z - 25), 'point trace hits the floor below the box');
    finally
      Col.Free;
    end;
  finally
    Bsp.Free;
  end;
  { Box against a box (monsters) }
  T := BoxTraceAgainstBox(Vector3(-100, 0, 0), Vector3(100, 0, 0), Mins, Maxs,
    Vector3(-16, -16, -24), Vector3(16, 16, 32), CONTENTS_MONSTER);
  Check((T.Fraction < 1) and SameValue(T.EndPos.X, -32, 0.1) and (T.Normal.X = -1), 'box trace stops at a monster box');
  T := BoxTraceAgainstBox(Vector3(0, 0, 0), Vector3(0, 0, 0), Mins, Maxs,
    Vector3(-16, -16, -24), Vector3(16, 16, 32), CONTENTS_MONSTER);
  Check(T.StartSolid and T.AllSolid, 'box inside a monster box is solid');
end;

procedure TestMonsterJump;
var
  Root: TCastleRootTransform;
  Floor: TCastleBox;
  Ent: TQuakeEntity;
  M: TQuakeMonster;
  I: Integer;
  MaxY, StartX: Single;
  Landed: Boolean;
begin
  { trigger_monsterjump: a soldier on a floor thrown with 200 forward and
    200 up flies about 100 units (0.5 s of flight under gravity 800) }
  Root := TCastleRootTransform.Create(nil);
  Ent := TQuakeEntity.Create;
  try
    Floor := TCastleBox.Create(Root);
    Floor.Size := Vector3(4000, 2, 4000);
    Floor.Translation := Vector3(0, -1, 0);
    Root.Add(Floor);
    Ent.SetField('classname', 'monster_soldier');
    M := TQuakeMonster.CreateMonster(Root, FindMonsterDef('monster_soldier'), Ent, Vector3(0, 24, 0), 0);
    try
      StartX := M.Transform.Translation.X;
      M.MonsterJump(Vector3(200, 0, 0), 200);
      Check(M.Jumping, 'monster on the ground takes off');
      MaxY := 0;
      Landed := False;
      for I := 1 to 100 do
      begin
        M.UpdateAI(0.01, Vector3(10000, 0, 0));
        MaxY := Max(MaxY, M.Transform.Translation.Y);
        if not M.Jumping then
        begin
          Landed := True;
          Break;
        end;
      end;
      Check(Landed and SameValue(M.Transform.Translation.Y, 24, 1), 'monster lands back on the floor');
      Check(SameValue(MaxY, 24 + 25, 3), 'jump peaks 25 units up (200^2 / 1600)');
      Check(SameValue(M.Transform.Translation.X - StartX, 100, 8), 'jump carries it ~100 units forward');
    finally
      M.Free;
    end;
  finally
    Ent.Free;
    Root.Free;
  end;
end;

procedure TestCurrents;
var
  V: TVector3;
begin
  { PM_AddCurrents }
  V := PMCurrentVelocity(0, 0, True, CONTENTS_SOLID or CONTENTS_CURRENT_90);
  Check(SameValue(V.Y, 100) and SameValue(V.X, 0), 'conveyor belt (CURRENT_90) moves the player 100 along +Y');
  V := PMCurrentVelocity(0, 0, False, CONTENTS_SOLID or CONTENTS_CURRENT_90);
  Check(V.IsZero, 'no conveyor push in the air');
  V := PMCurrentVelocity(CONTENTS_WATER or CONTENTS_CURRENT_180, 2, False, 0);
  Check(SameValue(V.X, -400), 'water current (CURRENT_180) pushes 400 along -X while swimming');
  V := PMCurrentVelocity(CONTENTS_WATER or CONTENTS_CURRENT_UP, 1, True, CONTENTS_SOLID);
  Check(SameValue(V.Z, 200), 'wading on the ground halves a water current');
end;

procedure TestGibs;
var
  V: TVector3;
  G: TMonsterGibs;
  P: TGibPiece;
  N: Integer;
begin
  { VelocityForDamage + ClipGibVelocity }
  V := GibVelocity(20, 1, 0, 0);
  Check(SameValue(V.X, 70) and SameValue(V.Z, -70) and SameValue(V.Y, 200), 'weak hits throw gibs at 0.7 speed, at least 200 up');
  V := GibVelocity(200, 1, 1, 1);
  Check(SameValue(V.X, 120) and SameValue(V.Y, 360), 'strong hits throw gibs at 1.2 speed');
  { Per-class gibs from the die functions }
  G := MonsterGibs('monster_soldier');
  N := 0;
  for P in G.Pieces do
    N := N + P.Count;
  Check((G.GibHealth = -30) and (N = 5), 'soldier: gib health -30, 5 pieces');
  G := MonsterGibs('monster_tank');
  Check((G.GibHealth = -200) and G.Pieces[High(G.Pieces)].Metallic, 'tank: gib health -200, metal gear head');
  Check(MonsterGibs('monster_flyer').Explodes, 'flyer explodes instead of leaving a corpse');
end;

procedure TestClock;
begin
  { func_clock_format_countdown and target_string_use }
  Check(ClockText(0, 7) = ' 7', 'clock style 0: seconds');
  Check(ClockText(1, 65) = ' 1:05', 'clock style 1: minutes and zero-padded seconds');
  Check(ClockText(2, 3725) = ' 1:02:05', 'clock style 2: hours, minutes, seconds');
  Check((CharacterFrame(' 1:05', 2) = 1) and (CharacterFrame(' 1:05', 3) = 11) and
    (CharacterFrame('-', 1) = 10), 'target_character frames: digits, colon, minus');
  Check((CharacterFrame(' 1:05', 1) = 12) and (CharacterFrame(' 1:05', 9) = 12), 'blank for spaces and past the end');
end;

{ --retail <pak>: the full game's monsters' attack and walk / run tables
  against the retail models' frame names (CI has no retail data) }
{ Every Quake 1 variant's model has its archetype's frame count }
{ The gekk's water attack: bites of 5, then claws of 15 .. 19 }
procedure GekkWaterAttack;
var
  Seqs: TMonsterAttackSeqs;
  A: TMonsterAttack;
  D0, D1, D2, D3: Integer;
  BMins, BMaxs: TVector3;
begin
  { SP_monster_gekk: 48 x 48 x 48 (land_to_water lowers the top by 8) }
  MonsterBoxSize('monster_gekk', BMins, BMaxs);
  Check(TVector3.Equals(BMins, Vector3(-24, -24, -24)) and TVector3.Equals(BMaxs, Vector3(24, 24, 24)),
    'the gekk''s box is 48 x 48 x 48');
  Seqs := MonsterWaterAttackSeqs('monster_gekk');
  Check((Length(Seqs) = 1) and (Length(MonsterWaterAttackSeqs('monster_soldier')) = 0),
    'the gekk has one water attack, land monsters none');
  if Length(Seqs) = 0 then
    Exit;
  A := TMonsterAttack.Create;
  try
    A.Start(Seqs[0]);
    D0 := A.ShotDamage(0);
    D1 := A.ShotDamage(1);
    D2 := A.ShotDamage(2);
    D3 := A.ShotDamage(3);
    Check((Seqs[0].FirstFrame = 'attack_01') and (Seqs[0].Count = 21) and (Length(Seqs[0].FireFrames) = 4) and
      (D0 = 5) and (D1 = 5) and (D2 >= 15) and (D2 <= 19) and (D3 >= 15) and (D3 <= 19),
      'gekk_move_attack: bites of 5 on attack_05 and 10, claws of 15 .. 19 on 14 and 19');
  finally
    A.Free;
  end;
end;

{ --retail <pak> <xatrix pak0.pak>: the gekk's water frames and the fixbot's
  weld and laser frames on The Reckoning's models }
procedure TestXatrixModels;
const
  Runs: array[0..7] of record C, What, First: String; Count: Integer; end = (
    (C: 'monster_gekk'; What: 'water attack'; First: 'attack_01'; Count: 21),
    (C: 'monster_gekk'; What: 'swim'; First: 'amb_01'; Count: 4),
    (C: 'monster_gekk'; What: 'water death'; First: 'wdeath_01'; Count: 45),
    (C: 'monster_gekk'; What: 'water pain'; First: 'pain_01'; Count: 6),
    (C: 'monster_fixbot'; What: 'weld start'; First: 'weldstart_01'; Count: 10),
    (C: 'monster_fixbot'; What: 'weld'; First: 'weldmiddle_01'; Count: 7),
    (C: 'monster_fixbot'; What: 'weld end'; First: 'weldend_01'; Count: 7),
    (C: 'monster_fixbot'; What: 'laser'; First: 'shoot_01'; Count: 6));
var
  I, First, J: Integer;
  Mdl: TQuakeMd2;
  Ok: Boolean;
begin
  if Md2Manager.GetModel('models/monsters/gekk/tris.md2') = nil then
    Exit;
  for I := 0 to High(Runs) do
  begin
    Mdl := Md2Manager.GetModel(FindMonsterDef(Runs[I].C)^.Model);
    Ok := Mdl <> nil;
    if Ok then
    begin
      First := Mdl.FrameNames.IndexOf(Runs[I].First);
      Ok := (First >= 0) and (First + Runs[I].Count <= Mdl.FrameCount);
      if Ok then
        for J := First to First + Runs[I].Count - 1 do
          if FrameBase(Mdl.FrameNames[J]) <> FrameBase(Runs[I].First) then
          begin
            Ok := False;
            Writeln('  ', Runs[I].C, ': ', Runs[I].First, ' runs into ', Mdl.FrameNames[J]);
            Break;
          end;
    end;
    Check(Ok, Format('%s %s %s + %d on The Reckoning''s model', [Runs[I].C, Runs[I].What, Runs[I].First, Runs[I].Count]));
  end;
  Check(MonsterSwimSeq('monster_gekk').FirstFrame = Runs[1].First, 'the swim table is the checked one');
  Check(MonsterWaterAttackSeqs('monster_gekk')[0].FirstFrame = Runs[0].First, 'the water attack is the checked one');
end;

{ --retail <pak> <rogue pak0.pak>: Ground Zero's monsters' attack and move
  tables on its models (every sequence within one animation) }
procedure TestRogueWeaponModels;
var
  Slot: Integer;
  Mdl: TQuakeMd2;
begin
  { Weapon_Generic's frames within each view model }
  for Slot := ChainfistSlot to TeslaSlot do
  begin
    Mdl := Md2Manager.GetModel(WeaponDefs[Slot].ViewModel);
    Check((Mdl <> nil) and (Mdl.FrameCount > GunFrameDef(Slot).DeactivateLast),
      WeaponDefs[Slot].Name + '''s frames fit Ground Zero''s view model');
  end;
end;

procedure TestRogueModels;
const
  Classes: array[0..6] of String = ('monster_daedalus', 'monster_medic_commander', 'monster_stalker',
    'monster_turret', 'monster_carrier', 'monster_widow', 'monster_widow2');
var
  C: String;
  Mdl: TQuakeMd2;
  Seqs: TMonsterAttackSeqs;
  I: Integer;

  function SeqFits(const First: String; const Count: Integer): Boolean;
  var
    F, J: Integer;
  begin
    F := Mdl.FrameNames.IndexOf(First);
    Result := (F >= 0) and (F + Count <= Mdl.FrameCount);
    if Result then
      for J := F to F + Count - 1 do
        if FrameBase(Mdl.FrameNames[J]) <> FrameBase(First) then
        begin
          Writeln('  ', C, ': ', First, ' runs into ', Mdl.FrameNames[J]);
          Exit(False);
        end;
  end;

begin
  if Md2Manager.GetModel('models/monsters/stalker/tris.md2') = nil then
    Exit;
  for C in Classes do
  begin
    Mdl := Md2Manager.GetModel(FindMonsterDef(C)^.Model);
    if Mdl = nil then
    begin
      Check(False, C + ': its model is in the PAK');
      Continue;
    end;
    Seqs := MonsterAttackSeqs(C);
    for I := 0 to High(Seqs) do
      Check(SeqFits(Seqs[I].FirstFrame, Seqs[I].Count),
        Format('%s attack %s + %d on Ground Zero''s model', [C, Seqs[I].FirstFrame, Seqs[I].Count]));
    Check(SeqFits(MonsterMoveSeq(C, True).FirstFrame, Length(MonsterMoveSeq(C, True).Dists)) and
      SeqFits(MonsterMoveSeq(C, False).FirstFrame, Length(MonsterMoveSeq(C, False).Dists)),
      C + ' walk / run on Ground Zero''s model');
  end;
end;

procedure TestModQ1Models;
const
  Classes: array[0..33] of String = ('monster_ogre', 'monster_ogre_prototype', 'monster_ogre2_strogg',
    'monster_knight', 'monster_knight_prototype', 'monster_knight_strogg', 'monster_enforcer',
    'monster_enforcer_prototype', 'monster_enforcer_strogg', 'monster_soldier_grunt',
    'monster_soldier_grunt_double', 'monster_soldier_grunt_prototype', 'monster_soldier_strogg',
    'monster_zombie', 'monster_zombie_prototype', 'monster_zombie_strogg', 'monster_wizard',
    'monster_wizard_prototype', 'monster_wizard_strogg', 'monster_wizarcuda_strogg', 'monster_fiend',
    'monster_fiend_prototype', 'monster_fiend_strogg', 'monster_dog', 'monster_dog_prototype',
    'monster_hellknight', 'monster_hknight_prototype', 'monster_hknight_hyper', 'monster_hknight_bsk_strogg',
    'monster_shambler', 'monster_shambler_prototype', 'monster_shambler_strogg', 'monster_shamacudda',
    'monster_shalrath');
var
  C: String;
  Def: PQuakeMonsterDef;
  Mdl: TQuakeMd2;
begin
  for C in Classes do
  begin
    Def := FindMonsterDef(C);
    Mdl := nil;
    if Def <> nil then
      Mdl := Md2Manager.GetModel(Def^.Model);
    Check((Mdl <> nil) and (Mdl.FrameCount = Q1FrameCount(Q1Archetype(C))),
      Format('%s model has the Quake 1 frame count %d', [C, Q1FrameCount(Q1Archetype(C))]));
  end;
end;

{ misc_insane's frame ranges and the props' frames on the retail models }
procedure TestRetailInsaneAndProps;

  { '#first:count' covers frames named Prefix<From>..Prefix<From+count-1> }
  function RangeIs(const Mdl: TQuakeMd2; const Range, Prefix: String; const From: Integer): Boolean;
  var
    P, First, Count, I: Integer;
  begin
    P := Pos(':', Range);
    First := StrToIntDef(Copy(Range, 2, P - 2), -1);
    Count := StrToIntDef(Copy(Range, P + 1, MaxInt), 0);
    Result := (Mdl <> nil) and (First >= 0) and (First + Count <= Mdl.FrameCount);
    if Result then
      for I := 0 to Count - 1 do
        if Mdl.FrameNames[First + I] <> Prefix + IntToStr(From + I) then
        begin
          Writeln('  ', Range, ': frame ', First + I, ' is ', Mdl.FrameNames[First + I], ', not ', Prefix, From + I);
          Exit(False);
        end;
  end;

var
  Mdl: TQuakeMd2;
begin
  Mdl := Md2Manager.GetModel(InsaneDef.Model);
  Check((Mdl <> nil) and (Mdl.FrameCount = 282), 'insane marine model, 282 frames');
  Check(RangeIs(Mdl, InsaneStand, 'stand', 60) and RangeIs(Mdl, InsaneFidget, 'stand', 100) and
    RangeIs(Mdl, InsaneWalkNormal, 'walk', 27) and RangeIs(Mdl, InsaneWalkInsane, 'walk', 1),
    'insane stand / fidget / walk ranges on the model');
  Check(RangeIs(Mdl, InsanePain, 'st_pain', 2) and RangeIs(Mdl, InsaneDeath, 'st_death', 2) and
    RangeIs(Mdl, InsaneCrawl, 'crawl', 1) and RangeIs(Mdl, InsaneCrawlPain, 'cr_pain', 2) and
    RangeIs(Mdl, InsaneCrawlDeath, 'cr_death', 10) and RangeIs(Mdl, InsaneCross, 'cross', 1) and
    RangeIs(Mdl, InsaneStruggle, 'cross', 16),
    'insane pain / death / crawl / cross ranges on the model');
  Mdl := Md2Manager.GetModel('models/monsters/commandr/tris.md2');
  Check((Mdl <> nil) and (Mdl.FrameCount = 25) and (Mdl.FrameNames[1] = 'active01') and
    (Mdl.FrameNames[24] = 'active24'), 'commander body: inactive, then active01..24');
  Mdl := Md2Manager.GetModel('models/monsters/boss3/rider/tris.md2');
  Check((Mdl <> nil) and (Mdl.FrameNames[414] = 'stand201') and (Mdl.FrameNames[473] = 'stand260'),
    'standing Makron: stand201..stand260 are frames 414..473');
  Check((Md2Manager.GetModel('models/objects/minelite/light1/tris.md2') <> nil) and
    (Md2Manager.GetModel('models/objects/minelite/light2/tris.md2') <> nil) and
    (Md2Manager.GetModel('models/items/c_head/tris.md2') <> nil), 'mine lamps and the ancient head');
end;

procedure TestRetailMonsters;
const
  RetailClasses: array[0..13] of String = ('monster_gladiator', 'monster_chick', 'monster_mutant',
    'monster_brain', 'monster_floater', 'monster_hover', 'monster_flipper', 'monster_medic',
    'monster_supertank', 'monster_boss2', 'monster_jorg', 'monster_makron', 'monster_tank',
    'monster_tank_commander');

  procedure CheckRun(const C, What, FirstFrame: String; const Count: Integer; const Mdl: TQuakeMd2);
  var
    First, I: Integer;
    Ok: Boolean;
  begin
    First := Mdl.FrameNames.IndexOf(FirstFrame);
    Ok := (First >= 0) and (First + Count <= Mdl.FrameCount);
    if Ok then
      for I := First to First + Count - 1 do
        if FrameBase(Mdl.FrameNames[I]) <> FrameBase(FirstFrame) then
        begin
          Ok := False;
          Writeln('  ', C, ' ', What, ': ', FirstFrame, ' + ', Count, ' runs into ', Mdl.FrameNames[I]);
          Break;
        end;
    Check(Ok, Format('%s %s %s + %d on the retail model', [C, What, FirstFrame, Count]));
  end;

var
  C: String;
  Mdl: TQuakeMd2;
  Seq: TMonsterAttackSeq;
  Move: TMonsterMoveSeq;
  Run: Boolean;
begin
  for C in RetailClasses do
  begin
    Mdl := Md2Manager.GetModel(FindMonsterDef(C)^.Model);
    Check(Mdl <> nil, C + ' model in the retail PAK');
    if Mdl = nil then
      Continue;
    Check(Length(MonsterAttackSeqs(C)) > 0, C + ' has attack sequences');
    for Seq in MonsterAttackSeqs(C) do
      CheckRun(C, 'attack', Seq.FirstFrame, Seq.Count, Mdl);
    for Run in Boolean do
    begin
      Move := MonsterMoveSeq(C, Run);
      Check(Length(Move.Dists) > 0, C + ' has a walk / run table');
      CheckRun(C, 'move', Move.FirstFrame, Length(Move.Dists), Mdl);
    end;
  end;
  { Jorg's legs follow the rider's frames: the same names for its 188 }
  Mdl := Md2Manager.GetModel('models/monsters/boss3/jorg/tris.md2');
  Check((Mdl <> nil) and (Mdl.FrameCount = 188), 'Jorg legs model, 188 frames');
  TestRetailInsaneAndProps;
end;

{ Call of the Void's Quake 1 monsters: tables inside one $frame group each }
procedure TestQ1Monsters;
const
  Classes: array[0..12] of String = ('monster_ogre', 'monster_knight', 'monster_enforcer',
    'monster_soldier_grunt', 'monster_zombie', 'monster_wizard', 'monster_fiend', 'monster_dog',
    'monster_hellknight', 'monster_shambler', 'monster_shalrath', 'monster_fish', 'monster_spawn');
var
  C: String;
  A: TQ1Archetype;
  Seq: TMonsterAttackSeq;
  Move: TMonsterMoveSeq;
  Run, AllInside: Boolean;

  function Inside(const FirstFrame: String; const Count: Integer): Boolean;
  var
    Idx, GFirst, GCount: Integer;
  begin
    Idx := StrToIntDef(Copy(FirstFrame, 2, MaxInt), -1);
    Result := (FirstFrame <> '') and (FirstFrame[1] = '#') and Q1GroupAt(A, Idx, GFirst, GCount) and
      (Idx + Count <= GFirst + GCount);
    if not Result then
      Writeln('  ', C, ': ', FirstFrame, ' + ', Count, ' leaves its frame group');
  end;

begin
  CheckEquals(147, Q1FrameCount(qaOgre), 'Quake 1 ogre: 147 frames');
  CheckEquals(61, Q1FrameIndex(qaOgre, 'shoot', 1), 'ogre shoot1 is frame 61');
  CheckEquals(114, Q1FrameCount(qaGrunt), 'Quake 1 grunt: 114 frames');
  CheckEquals(54, Q1FrameCount(qaScrag), 'Quake 1 scrag: 54 frames');
  Check(Q1Archetype('monster_ogre_strogg') = qaNone, 'the 90-frame strogg ogre keeps the generic AI');
  Check(Q1Archetype('monster_knight_strogg') = qaKnight, 'the strogg knight is a Quake 1 knight');
  Check(Q1AnimRange(qaOgre, 'walk') = '#9:16', 'ogre walk animation range');
  AllInside := True;
  for C in Classes do
  begin
    A := Q1Archetype(C);
    Check(Length(MonsterAttackSeqs(C)) > 0, C + ' has Quake 1 attacks');
    for Seq in MonsterAttackSeqs(C) do
      AllInside := Inside(Seq.FirstFrame, Seq.Count) and AllInside;
    for Run in Boolean do
    begin
      Move := MonsterMoveSeq(C, Run);
      AllInside := (Length(Move.Dists) > 0) and Inside(Move.FirstFrame, Length(Move.Dists)) and AllInside;
    end;
  end;
  Check(AllInside, 'Quake 1 monster tables stay inside their $frame groups');
end;

procedure TestMonsterMoves;
const
  MonsterClasses: array[0..8] of String = ('monster_soldier_light', 'monster_soldier', 'monster_soldier_ss',
    'monster_infantry', 'monster_gunner', 'monster_berserk', 'monster_flyer', 'monster_parasite',
    'monster_tank');
var
  C: String;
  Run: Boolean;
  Seq: TMonsterMoveSeq;
  Mdl: TQuakeMd2;
  First, I: Integer;
  AllMatch: Boolean;
  Anim: TMonsterMoveAnim;
begin
  { Every walk / run loop lies on the frames of one model animation }
  AllMatch := True;
  for C in MonsterClasses do
  begin
    Mdl := Md2Manager.GetModel(FindMonsterDef(C)^.Model);
    for Run in Boolean do
    begin
      Seq := MonsterMoveSeq(C, Run);
      First := -1;
      if Mdl <> nil then
        First := Mdl.FrameNames.IndexOf(Seq.FirstFrame);
      if (Length(Seq.Dists) = 0) or (First < 0) or (First + Length(Seq.Dists) > Mdl.FrameCount) then
      begin
        AllMatch := False;
        Writeln('  ', C, ': move frames ', Seq.FirstFrame, ' missing');
        Continue;
      end;
      for I := First to First + High(Seq.Dists) do
        if FrameBase(Mdl.FrameNames[I]) <> FrameBase(Seq.FirstFrame) then
        begin
          AllMatch := False;
          Writeln('  ', C, ': ', Seq.FirstFrame, ' runs into ', Mdl.FrameNames[I]);
          Break;
        end;
    end;
  end;
  Check(AllMatch, 'monster walk / run loops match the demo models frame names');
  CheckEquals(0, Length(MonsterMoveSeq('monster_kamikaze', True).Dists), 'monsters without a move table keep their speed');
  Check((Length(MonsterMoveSeq('monster_gekk', True).Dists) = 6) and (MonsterMoveSeq('monster_gladb', True).FirstFrame = 'run1'),
    'the gekk runs on run_01 .. 06, the beta gladiator like the gladiator');
  { The gekk in water: amb_01 .. 04 at 16 a frame, bites then claws }
  Check((MonsterSwimSeq('monster_gekk').FirstFrame = 'amb_01') and
    SameValue(MoveSeqSpeed(MonsterSwimSeq('monster_gekk')), 160, 0.01) and
    (Length(MonsterSwimSeq('monster_soldier').Dists) = 0), 'the gekk swims on amb_01 .. 04 at 160 a second, others don''t swim');
  GekkWaterAttack;
  { Ground Zero: the daedalus is a hover with a power screen's mass, the
    commander a medic that calls reinforcements }
  Check((XatrixBaseClass('monster_daedalus') = 'monster_hover') and
    (XatrixBaseClass('monster_medic_commander') = 'monster_medic') and
    (MonsterAttackSeqs('monster_daedalus')[0].FirstFrame = 'attak101') and
    (MonsterAttackSeqs('monster_medic_commander')[High(MonsterAttackSeqs('monster_medic_commander'))].Kind = akSummon) and
    (MonsterMass('monster_daedalus') = 225) and (MonsterMass('monster_medic_commander') = 600),
    'the daedalus and the medic commander are the hover''s and the medic''s variants');
  Check((MonsterMoveSeq('monster_stalker', True).FirstFrame = 'run01') and
    (Length(MonsterMoveSeq('monster_stalker', False).Dists) = 8) and
    (MonsterAttackSeqs('monster_turret')[0].FirstFrame = 'pow01'),
    'the stalker runs on run01 .. 04 and walks on walk01 .. 08; the turret fires on pow01');
  { Ground Zero's bosses: the carrier's flyers and the Widow's stalkers,
    her heat beam; the Widows' walks at MODEL_SCALE 2 }
  Check((MonsterAttackSeqs('monster_carrier')[High(MonsterAttackSeqs('monster_carrier'))].Kind = akSummon) and
    (MonsterAttackSeqs('monster_widow2')[0].Kind = akHeatBeam) and
    SameValue(MonsterMoveSeq('monster_widow', True).Dists[0], 5.58, 0.01) and
    (MonsterMass('monster_widow2') = 2500) and (MonsterGibs('monster_widow2').GibHealth = -900),
    'the carrier and the Widow: summons, heat beam, doubled walk, mass, gib health');
  { Models drawn from Quake's origin: mins.z above the box's bottom }
  Check(SameValue(MonsterModelOffset('monster_soldier'), 0) and SameValue(MonsterModelOffset('monster_chick'), -24) and
    SameValue(MonsterModelOffset('monster_tank'), -8) and SameValue(MonsterModelOffset('monster_jorg'), -24) and
    SameValue(MonsterModelOffset('monster_chick_heat'), -24) and SameValue(MonsterModelOffset('monster_stalker'), -6) and
    SameValue(MonsterModelOffset('monster_carrier'), 0) and SameValue(MonsterModelOffset('monster_turret'), 0),
    'monster models drawn lower by -24 - mins.z (chick, tank, Jorg, stalker), not flyers kept as Quake''s');
  { Quake 2 paces: 10 frames a second of ai_run distances }
  Check(SameValue(MoveSeqSpeed(MonsterMoveSeq('monster_soldier', True)), 121.67, 0.01) and
    SameValue(MoveSeqSpeed(MonsterMoveSeq('monster_tank', True)), 46.875, 0.01) and
    SameValue(MoveSeqSpeed(MonsterMoveSeq('monster_parasite', True)), 254.29, 0.01),
    'soldier runs 122, tank 47, parasite 254 units a second');
  Anim := TMonsterMoveAnim.Create;
  try
    Anim.Start(MonsterMoveSeq('monster_infantry', True));
    Anim.Update(0.25);
    Check((Anim.Frame = 2) and SameValue(Anim.Speed, 50) and SameValue(Anim.FrameLerp, 0.5, 0.01),
      'infantry run: frame 3 after 0.25 s moves 5 a frame');
    Anim.Update(0.6);
    CheckEquals(0, Anim.Frame, 'the run loop wraps around');
  finally
    Anim.Free;
  end;
end;

{ A small level: room A (floor 0, ceiling 128) and room B east of it one
  step up (floor 16, ceiling 192, part sky), a light in A }
function MakeTestLevel: TQuakeLevel;
var
  X, Y: Integer;
begin
  Result := TQuakeLevel.Create(10, 8);
  Result.Name := 'unittest_level';
  for Y := 1 to 6 do
  begin
    for X := 1 to 4 do
      Result.SetOpen(X, Y, 0, 128);
    for X := 5 to 8 do
      Result.SetOpen(X, Y, 16, 192, 1);
  end;
  Result.Cell(7, 3)^.Sky := True;
  Result.AddEntityAtCell('info_player_start', 2, 3, 0);
  Result.AddEntityAtCell('light', 2, 3).SetKey('light', '300');
  Result.AddEntityAtCell('monster_soldier', 7, 4, 180);
end;

procedure TestLevelBsp;
const
  Mins: TVector3 = (X: -16; Y: -16; Z: -24);
  Maxs: TVector3 = (X: 16; Y: 16; Z: 32);
var
  Level, Loaded: TQuakeLevel;
  MapName: String;
  Bsp: TQuakeBsp;
  Col: TQuakeCollision;
  T: TQuakeTrace;
  Color: TVector3;
  Stream: TMemoryStream;
  Stats: TBspBuildStats;
begin
  Level := MakeTestLevel;
  try
    { JSON round trip }
    Stream := TMemoryStream.Create;
    Loaded := TQuakeLevel.Create(3, 3);
    try
      Level.SaveToStream(Stream);
      Stream.Position := 0;
      Loaded.LoadFromStream(Stream);
      Check((Loaded.Width = 10) and (Loaded.Height = 8) and (Loaded.Cell(7, 3)^.Sky) and
        (Loaded.Cell(5, 2)^.Floor = 16) and (Loaded.Cell(5, 2)^.Theme = 1) and Loaded.Cell(0, 0)^.Solid and
        (Loaded.Entities.Count = 3) and (Loaded.Entities[1].Key('light') = '300'),
        'level JSON saves and loads cells and entities');
    finally
      Loaded.Free;
      Stream.Free;
    end;

    Stream := BuildLevelBsp(Level, Stats);
    Stream.Free;
    { One region per uniform rectangle: room A, room B split around its sky cell }
    Check((Stats.Clusters >= 2) and (Stats.Faces > 0) and (Stats.LightBytes > 0), 'level builds into a BSP');

    MapName := RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Check(Bsp.LoadFromPak('maps/' + MapName + '.bsp'), 'the built level loads as a Quake 2 map');
      Check((Bsp.ModelCount = 1) and (Bsp.ClusterCount = Stats.Clusters) and
        (Bsp.FindEntity('monster_soldier') <> nil) and (Bsp.FindEntity('info_player_start') <> nil),
        'built map: one model, its clusters and the level''s entities');
      Check((Bsp.PointContents(Vector3(160, 224, 64)) and CONTENTS_SOLID) = 0, 'room A is empty');
      Check((Bsp.PointContents(Vector3(32, 224, 64)) and CONTENTS_SOLID) <> 0, 'the wall cell is solid');
      Check((Bsp.PointContents(Vector3(160, 224, -8)) and CONTENTS_SOLID) <> 0, 'below the floor is solid');
      Check((Bsp.PointContents(Vector3(400, 224, 160)) and CONTENTS_SOLID) = 0, 'room B is higher');
      Col := TQuakeCollision.Create(Bsp);
      try
        T := Col.BoxTrace(Vector3(160, 224, 64), Vector3(160, 224, -200), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check((T.Fraction < 1) and SameValue(T.EndPos.Z, 24, 0.2) and (T.Normal.Z > 0.9),
          'the player stands on room A''s floor (origin 24 above it)');
        T := Col.BoxTrace(Vector3(160, 224, 24), Vector3(160, 224, 300), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check(SameValue(T.EndPos.Z, 128 - 32, 0.2), 'room A''s ceiling stops the player');
        T := Col.BoxTrace(Vector3(160, 224, 24.1), Vector3(-200, 224, 24.1), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check(SameValue(T.EndPos.X, 64 + 16, 0.2), 'the west wall stops the player');
        T := Col.BoxTrace(Vector3(160, 224, 24.1), Vector3(500, 224, 24.1), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check(SameValue(T.EndPos.X, 320 - 16, 0.2) and (T.Normal.X < -0.9),
          'the 16 unit step up to room B blocks a flat move (pmove steps up)');
        T := Col.BoxTrace(Vector3(160, 224, 44), Vector3(500, 224, 44), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check(T.Fraction = 1, 'above the step the player walks into room B');
      finally
        Col.Free;
      end;
      Check(Bsp.LightPoint(Vector3(160, 224, 40), Color) and (Color.X > 0.3),
        'models in room A are lit by the light (R_LightPoint finds the lightmap)');
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
end;

{ Compiled levels get a grid PVS: rooms behind walls or around corners are
  out of it, a straight corridor joins them }
procedure TestLevelVis;
var
  Level: TQuakeLevel;
  Bsp: TQuakeBsp;
  Stats: TBspBuildStats;
  X, Y: Integer;

  function ClusterAt(const CX, CY: Integer): Integer;
  begin
    Result := Bsp.LeafCluster(Bsp.PointLeaf(Vector3((CX + 0.5) * LevelCellSize, (CY + 0.5) * LevelCellSize, 40)));
  end;

  function Sees(const Phs: Boolean; const AX, AY, BX, BY: Integer): Boolean;
  var
    Row: TBytes;
    C: Integer;
  begin
    if Phs then
      Bsp.ClusterPHS(ClusterAt(AX, AY), Row)
    else
      Bsp.ClusterPVS(ClusterAt(AX, AY), Row);
    C := ClusterAt(BX, BY);
    Result := (C >= 0) and ((Row[C shr 3] and (1 shl (C and 7))) <> 0);
  end;

  function Load(const Name: String): Boolean;
  begin
    Level.Name := Name;
    FreeAndNil(Bsp);
    Bsp := TQuakeBsp.Create;
    Result := Bsp.LoadFromPak('maps/' + RegisterLevelMap(Level) + '.bsp');
  end;

begin
  Bsp := nil;
  Level := TQuakeLevel.Create(16, 16);
  try
    { Room A (1..4, 1..4), room B (9..12, 1..4) behind a wall; room C
      (9..12, 8..12) reached from A by a corridor turning a corner }
    for Y := 1 to 4 do
      for X := 1 to 4 do
      begin
        Level.SetOpen(X, Y, 0, 128);
        Level.SetOpen(X + 8, Y, 0, 128);
      end;
    for Y := 8 to 12 do
      for X := 9 to 12 do
        Level.SetOpen(X, Y, 0, 128);
    for Y := 5 to 10 do
      Level.SetOpen(2, Y, 0, 128);
    for X := 3 to 8 do
      Level.SetOpen(X, 10, 0, 128);
    Level.AddEntityAtCell('info_player_start', 2, 2, 0);
    Check(Load('unittest_vis'), 'the vis test level loads');
    Check((ClusterAt(2, 2) >= 0) and (ClusterAt(10, 2) >= 0) and (ClusterAt(10, 10) >= 0),
      'rooms and corridors have clusters');
    Check(Sees(False, 2, 2, 3, 3) and Sees(False, 2, 2, 2, 6) and Sees(False, 2, 9, 5, 10),
      'a room sees itself and the corridor leaving it, the corridor its bend');
    Check((not Sees(False, 2, 2, 10, 2)) and not Sees(False, 10, 2, 2, 2),
      'rooms behind a wall are out of each other''s PVS');
    Check(not Sees(False, 2, 2, 10, 10), 'a room around a corner is out of the PVS');
    Check(Sees(True, 2, 6, 10, 10) and not Sees(True, 2, 2, 10, 2),
      'the PHS reaches one room further (the corridor hears room C), not through walls');

    { A straight corridor between A and B: they see each other }
    for X := 5 to 8 do
      Level.SetOpen(X, 2, 0, 128);
    Check(Load('unittest_vis2') and Sees(False, 2, 2, 10, 2) and Sees(False, 1, 1, 12, 3) and
      not Sees(False, 2, 2, 10, 10),
      'a straight corridor joins the PVS of both rooms');

    BuildLevelBsp(Level, Stats).Free;
    Check((Stats.VisPercent > 0) and (Stats.VisPercent < 100), 'the build reports the share of visible clusters');
  finally
    Bsp.Free;
    Level.Free;
  end;
end;

procedure TestLevelDoorsWater;
const
  Mins: TVector3 = (X: -16; Y: -16; Z: -24);
  Maxs: TVector3 = (X: 16; Y: 16; Z: 32);
var
  Level: TQuakeLevel;
  Bsp: TQuakeBsp;
  Col: TQuakeCollision;
  T: TQuakeTrace;
  Door: TQuakeEntity;
  X, Y: Integer;
begin
  { Room A (x 1..4) and room B (x 6..11) joined at x 5 by a 2-cell door
    (y 3..4); a pool (floor -64, water up to -8) in room B }
  Level := TQuakeLevel.Create(14, 8);
  try
    Level.Name := 'unittest_doors';
    for Y := 1 to 6 do
    begin
      for X := 1 to 4 do
        Level.SetOpen(X, Y, 0, 128);
      for X := 6 to 11 do
        Level.SetOpen(X, Y, 0, 128);
    end;
    for Y := 3 to 4 do
    begin
      Level.SetOpen(5, Y, 0, 128);
      Level.Cell(5, Y)^.Door := True;
    end;
    for Y := 2 to 4 do
      for X := 8 to 10 do
      begin
        Level.Cell(X, Y)^.Floor := -64;
        Level.Cell(X, Y)^.Wet := True;
        Level.Cell(X, Y)^.Water := -8;
      end;
    Level.AddEntityAtCell('info_player_start', 2, 3);
    Level.AddEntityAtCell('light', 3, 3);
    RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Check(Bsp.LoadFromPak('maps/unittest_doors.bsp'), 'a level with a door and water builds and loads');
      Check(Bsp.ModelCount = 2, 'the door is a brush model (*1)');
      Door := Bsp.FindEntity('func_door');
      Check((Door <> nil) and (Door.Model = '*1') and SameValue(Door.Angle, -1), 'the door is a func_door moving up');
      Check((Bsp.PointContents(Vector3(9 * 64 + 32, 3 * 64 + 32, -20)) and CONTENTS_WATER) <> 0,
        'the pool is water');
      Check((Bsp.PointContents(Vector3(9 * 64 + 32, 3 * 64 + 32, 40)) and CONTENTS_WATER) = 0,
        'above the pool is air');
      Col := TQuakeCollision.Create(Bsp);
      try
        T := Col.BoxTrace(Vector3(160, 224, 25), Vector3(450, 224, 25), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check(T.Fraction = 1, 'the world is open where the door is');
        T := Col.BoxTrace(Vector3(160, 224, 25), Vector3(450, 224, 25), Mins, Maxs,
          Bsp.Models[1].HeadNode, MASK_PLAYERSOLID);
        Check((T.Fraction < 1) and SameValue(T.EndPos.X, 5 * 64 - 16, 0.2), 'the closed door blocks the doorway');
        Check((Col.PointContents(Vector3(9 * 64 + 32, 3 * 64 + 32, -20), 0) and CONTENTS_WATER) <> 0,
          'the pool has a water brush');
      finally
        Col.Free;
      end;
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
end;

{ Slime, key doors (a lock per key: one trigger_key opens all its doors)
  and teleporters linked in order }
procedure TestLevelKeysSlime;
var
  Level, Loaded: TQuakeLevel;
  Bsp: TQuakeBsp;
  E: TQuakeEntity;
  X, Y, KeyTriggers, Touchers, KeyDoorCount: Integer;
  Stream: TMemoryStream;
  TeleOk: Boolean;
  Dests: TQuakeEntityList;
begin
  { Room A (1..4), a blue key door at x 5 (rows 1-2 and 4-5: two doors),
    room B (6..10); slime in A; a teleporter in A to B }
  Level := TQuakeLevel.Create(12, 8);
  try
    Level.Name := 'unittest_keys';
    for Y := 1 to 6 do
      for X := 1 to 10 do
        Level.SetOpen(X, Y, 0, 160);
    for Y := 1 to 6 do
      if Y <> 3 then
      begin
        Level.Cell(5, Y)^.Door := True;
        Level.Cell(5, Y)^.Key := 1;
      end
      else
        Level.Cell(5, Y)^.Solid := True;
    for Y := 5 to 6 do
      for X := 2 to 3 do
      begin
        Level.Cell(X, Y)^.Floor := -32;
        Level.Cell(X, Y)^.Wet := True;
        Level.Cell(X, Y)^.Slime := True;
        Level.Cell(X, Y)^.Water := -16;
      end;
    Level.AddEntityAtCell('info_player_start', 2, 2);
    Level.AddEntityAtCell('misc_teleporter', 3, 3);
    Level.AddEntityAtCell('misc_teleporter_dest', 8, 3);

    Stream := TMemoryStream.Create;
    Loaded := TQuakeLevel.Create(3, 3);
    try
      Level.SaveToStream(Stream);
      Stream.Position := 0;
      Loaded.LoadFromStream(Stream);
      Check(Loaded.Cell(2, 5)^.Slime and CellHasWater(Loaded.Cell(2, 5)) and Loaded.Cell(5, 1)^.Door and
        (Loaded.Cell(5, 1)^.Key = 1) and (Loaded.Cell(5, 1)^.Channel = 0) and not Loaded.Cell(4, 1)^.Slime,
        'slime and key doors save and load');
    finally
      Loaded.Free;
      Stream.Free;
    end;

    RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Check(Bsp.LoadFromPak('maps/unittest_keys.bsp'), 'the key / slime level loads');
      Check((Bsp.PointContents(Vector3(2.5 * 64, 5.5 * 64, -24)) and CONTENTS_SLIME) <> 0,
        'slime cells are CONTENTS_SLIME');
      KeyTriggers := 0;
      Touchers := 0;
      KeyDoorCount := 0;
      TeleOk := False;
      for E in Bsp.Entities do
      begin
        if E.ClassName = 'trigger_key' then
        begin
          Inc(KeyTriggers);
          Check((E.GetField('item') = 'key_blue_key') and (E.Target = 'keydoor1') and (E.TargetName = 'keylock1'),
            'the blue key''s trigger_key opens the blue doors');
        end;
        if (E.ClassName = 'trigger_multiple') and (E.Target = 'keylock1') and (Copy(E.Model, 1, 1) = '*') then
          Inc(Touchers);
        if (E.ClassName = 'func_door') and (E.TargetName = 'keydoor1') then
          Inc(KeyDoorCount);
        if (E.ClassName = 'misc_teleporter') and (E.Target = 'teleport1') then
        begin
          Dests := Bsp.FindByTargetName('teleport1');
          TeleOk := (Dests.Count = 1) and (Dests[0].ClassName = 'misc_teleporter_dest');
          Dests.Free;
        end;
      end;
      Check((KeyDoorCount = 2) and (Touchers = 2) and (KeyTriggers = 1),
        'two locked doors, a touch trigger each, one trigger_key for their key');
      Check(TeleOk, 'a teleporter without a target goes to the destination of its number');
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
end;

{ Ladders (a solid ladder brush against the step, for the player only)
  and lava (CONTENTS_LAVA, a texture made in memory) }
procedure TestLevelLaddersLava;
const
  Mins: TVector3 = (X: -16; Y: -16; Z: -24);
  Maxs: TVector3 = (X: 16; Y: 16; Z: 32);
var
  Level, Loaded: TQuakeLevel;
  Bsp: TQuakeBsp;
  Col: TQuakeCollision;
  T: TQuakeTrace;
  X, Y: Integer;
  Stream: TMemoryStream;
begin
  { Room A (1..4, floor 0), a ledge (6..8, floor 128) beyond x 5; a ladder
    in (4, 3) up the ledge's step at x 5 (floor 128 too); lava in (2, 5) }
  Level := TQuakeLevel.Create(10, 8);
  try
    Level.Name := 'unittest_ladder';
    for Y := 1 to 6 do
    begin
      for X := 1 to 4 do
        Level.SetOpen(X, Y, 0, 256);
      for X := 5 to 8 do
        Level.SetOpen(X, Y, 128, 256);
    end;
    Level.Cell(4, 3)^.Ladder := True;
    Level.Cell(2, 5)^.Floor := -32;
    Level.Cell(2, 5)^.Wet := True;
    Level.Cell(2, 5)^.Lava := True;
    Level.Cell(2, 5)^.Water := -16;
    Level.AddEntityAtCell('info_player_start', 2, 2);
    Check(Level.LadderDir(4, 3) = 0, 'the ladder climbs to the higher neighbour (+X)');
    Check(Level.LadderDir(2, 2) = -1, 'no ladder direction without a step');

    Stream := TMemoryStream.Create;
    Loaded := TQuakeLevel.Create(3, 3);
    try
      Level.SaveToStream(Stream);
      Stream.Position := 0;
      Loaded.LoadFromStream(Stream);
      Check(Loaded.Cell(4, 3)^.Ladder and Loaded.Cell(2, 5)^.Lava and CellHasWater(Loaded.Cell(2, 5)) and
        not Loaded.Cell(2, 5)^.Slime, 'ladders and lava save and load');
    finally
      Loaded.Free;
      Stream.Free;
    end;

    RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Check(Bsp.LoadFromPak('maps/unittest_ladder.bsp') and Pak.FileExists('textures/' + LevelLavaTexture + '.wal'),
        'the ladder / lava level loads, with the lava texture made in memory');
      Check((Bsp.PointContents(Vector3(2.5 * 64, 5.5 * 64, -24)) and CONTENTS_LAVA) <> 0, 'lava cells are CONTENTS_LAVA');
      Check(Bsp.PointInLadder(Vector3(5 * 64 - 4, 3.5 * 64, 64)) and not Bsp.PointInLadder(Vector3(5 * 64 - 4, 3.5 * 64, 140)),
        'the ladder brush stands against the step, up to its top');
      Col := TQuakeCollision.Create(Bsp);
      try
        T := Col.BoxTrace(Vector3(4 * 64, 3.5 * 64, 40), Vector3(5 * 64, 3.5 * 64, 40), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check(SameValue(T.EndPos.X, 5 * 64 - LevelLadderDepth - 16, 0.2) and ((T.Contents and CONTENTS_LADDER) <> 0),
          'the player bumps into the ladder (CONTENTS_LADDER, Quake 2''s ladder test)');
        T := Col.BoxTrace(Vector3(4 * 64, 3.5 * 64, 40), Vector3(5 * 64, 3.5 * 64, 40), Mins, Maxs, 0, MASK_MONSTERSOLID);
        Check(SameValue(T.EndPos.X, 5 * 64 - 16, 0.2), 'monsters walk up to the wall behind it');
      finally
        Col.Free;
      end;
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
end;

{ Ramps: a sloped floor node and wedge brush, walkable }
procedure TestLevelRamps;
const
  Mins: TVector3 = (X: -16; Y: -16; Z: -24);
  Maxs: TVector3 = (X: 16; Y: 16; Z: 32);
var
  Level, Loaded: TQuakeLevel;
  Bsp: TQuakeBsp;
  Col: TQuakeCollision;
  T: TQuakeTrace;
  Color: TVector3;
  X, Y: Integer;
  Stream: TMemoryStream;
begin
  { Floor 0 (x 1..3), a ramp in x 4 rising to floor 32 (x 5..8) }
  Level := TQuakeLevel.Create(10, 6);
  try
    Level.Name := 'unittest_ramp';
    for Y := 1 to 4 do
    begin
      for X := 1 to 4 do
        Level.SetOpen(X, Y, 0, 192);
      for X := 5 to 8 do
        Level.SetOpen(X, Y, 32, 192);
      Level.Cell(4, Y)^.Ramp := True;
    end;
    Level.AddEntityAtCell('info_player_start', 2, 2);
    Level.AddEntityAtCell('light', 4, 2).SetKey('light', '400');
    Check((Level.RampDir(4, 2) = 0) and (Level.RampDir(2, 2) = -1), 'a ramp rises towards its higher neighbour');
    Check(SameValue(Level.FloorAt(4, 2, 4.5 * 64, 2.5 * 64), 16, 0.01) and SameValue(Level.FloorAt(4, 2, 5 * 64, 0), 32, 0.01),
      'the floor of a ramp slopes along it');
    Stream := TMemoryStream.Create;
    Loaded := TQuakeLevel.Create(3, 3);
    try
      Level.SaveToStream(Stream);
      Stream.Position := 0;
      Loaded.LoadFromStream(Stream);
      Check(Loaded.Cell(4, 3)^.Ramp and not Loaded.Cell(3, 3)^.Ramp, 'ramps save and load');
    finally
      Loaded.Free;
      Stream.Free;
    end;

    RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Check(Bsp.LoadFromPak('maps/unittest_ramp.bsp'), 'the ramp level loads');
      Col := TQuakeCollision.Create(Bsp);
      try
        { Dropping onto the middle of the ramp: its box corner touches at
          x 4.5 * 64 - 16 (floor 8 there; box bottom 24 below the origin) }
        T := Col.BoxTrace(Vector3(4.5 * 64, 2.5 * 64, 120), Vector3(4.5 * 64, 2.5 * 64, -50), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check((T.Fraction < 1) and SameValue(T.EndPos.Z, 24 + 24, 0.5) and (T.Normal.Z > 0.7) and (T.Normal.Z < 0.99),
          'the player lands on the slope (a walkable, tilted plane)');
        T := Col.BoxTrace(Vector3(2 * 64, 2.5 * 64, 24.1), Vector3(7 * 64, 2.5 * 64, 24.1), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check((T.Fraction < 1) and (T.Normal.Z > 0.7), 'walking into the ramp meets its slope, not a wall');
      finally
        Col.Free;
      end;
      Check(Bsp.LightPoint(Vector3(4.5 * 64, 2.5 * 64, 40), Color) and (Color.X > 0.2),
        'models on the ramp are lit by its lightmap (R_LightPoint on the sloped node)');
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
end;

{ Windows: a glass pane that stops shots and the player, not sight }
procedure TestLevelWindows;
var
  Level, Loaded: TQuakeLevel;
  Bsp: TQuakeBsp;
  Col: TQuakeCollision;
  T: TQuakeTrace;
  X, Y: Integer;
  Stream: TMemoryStream;
  Report: TLevelGenReport;
  Seed: Cardinal;
  Windows, I: Integer;
  Glass, E: TQuakeEntity;
  Found: Boolean;
begin
  { Rooms A (x 1..4) and B (x 6..9) behind a wall at x 5 with a window in
    (5, 3): sill 48, top 144 }
  Level := TQuakeLevel.Create(11, 7);
  try
    Level.Name := 'unittest_window';
    for Y := 1 to 5 do
      for X := 1 to 9 do
        if X <> 5 then
          Level.SetOpen(X, Y, 0, 192);
    Level.SetOpen(5, 3, 48, 144);
    Level.Cell(5, 3)^.Window := True;
    Level.AddEntityAtCell('info_player_start', 2, 3);
    Check(Level.WindowAxis(5, 3) = 0, 'the window looks along X (open on both sides)');
    Stream := TMemoryStream.Create;
    Loaded := TQuakeLevel.Create(3, 3);
    try
      Level.SaveToStream(Stream);
      Stream.Position := 0;
      Loaded.LoadFromStream(Stream);
      Check(Loaded.Cell(5, 3)^.Window and (Loaded.Cell(5, 3)^.Floor = 48), 'windows save and load');
    finally
      Loaded.Free;
      Stream.Free;
    end;

    RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Check(Bsp.LoadFromPak('maps/unittest_window.bsp'), 'the window level loads');
      Col := TQuakeCollision.Create(Bsp);
      try
        { The glass is a brush model (breakable), the world is open there }
        T := Col.BoxTrace(Vector3(3 * 64, 3.5 * 64, 96), Vector3(8 * 64, 3.5 * 64, 96), TVector3.Zero, TVector3.Zero,
          0, MASK_SHOT);
        Check(T.Fraction = 1, 'the window''s opening is open in the world (the glass is a model)');
        T := Col.BoxTrace(Vector3(3 * 64, 3.5 * 64, 40), Vector3(8 * 64, 3.5 * 64, 40), TVector3.Zero, TVector3.Zero,
          0, MASK_OPAQUE);
        Check(T.Fraction < 1, 'below the sill is wall');
      finally
        Col.Free;
      end;
      Glass := nil;
      for E in Bsp.Entities do
        if (E.ClassName = 'func_explosive') and (E.GetField('_glass') = '1') then
          Glass := E;
      Check((Glass <> nil) and (Bsp.ModelCount = 2) and (Glass.GetInt('health', 0) > 0) and (Glass.GetInt('dmg', 0) = 0),
        'the glass is a shootable func_explosive without blast (Quake 2 glass)');
      Found := False;
      for I := 0 to High(Bsp.Brushes) do
        if Bsp.Brushes[I].Contents = CONTENTS_WINDOW then
          Found := True;
      Check(Found, 'its brush is CONTENTS_WINDOW: shots and the player stop, sight passes');
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;

  Windows := 0;
  for Seed := 1 to 12 do
  begin
    Level := GenerateLevel(Seed, DefaultLevelGenOptions, Report);
    Inc(Windows, Report.Windows);
    Level.Free;
  end;
  Check(Windows > 0, 'random levels have windows between areas');
end;

{ Audio polish: Quake 2's stereo loudness and the master limiter }
procedure TestSoundMixer;
var
  G: Single;
  I: Integer;
begin
  Check(SameValue(QuakePanLoudness(0), Sqrt(0.5), 1e-5) and SameValue(QuakePanLoudness(1), 1, 1e-5) and
    SameValue(QuakePanLoudness(-1), 1, 1e-5), 'Quake 2 panning: ahead -3 dB, at the sides full');
  Check(SameValue(LimiterTarget(1.5, 2), 1) and SameValue(LimiterTarget(4, 2), Sqrt(0.5), 1e-5),
    'the limiter keeps quiet mixes, compresses 2:1 above the threshold');
  G := LimiterStep(1, 0.5, 0.1);
  Check(G < 0.55, 'the limiter turns down within a tenth of a second (attack)');
  G := LimiterStep(0.5, 1, 0.1);
  Check((G > 0.55) and (G < 0.7), 'and comes back slowly (release)');
  G := 0.5;
  for I := 1 to 30 do
    G := LimiterStep(G, 1, 0.1);
  Check(G > 0.99, 'back to full volume after a few seconds');
end;

{ Themes of the full game's textures: a texture directory with enough
  plain textures becomes a theme (simulated with demo WALs under a new
  directory; runs last, it adds them to the PAKs) }
procedure TestLevelThemes;
const
  Copies: array[0..16] of array[0..1] of String = (
    ('floor3_1', 'floor1_1'), ('wslt1_1', 'wall1_1'), ('metal5_1', 'ceil1_1'), ('metal3_2', 'step1_1'),
    ('plite1_1', 'lite1_1'), ('metal1_1', 'metal1_1'), ('metal1_2', 'metal1_2'), ('metal2_2', 'metal2_2'),
    ('grate1_3', 'grate1_3'), ('grnx2_1', 'grnx2_1'), ('red1_2', 'red1_2'), ('box1_1', 'box1_1'),
    ('crate1_1', 'crate1_1'), ('comp1_1', 'comp1_1'), ('c_met5_1', 'c_met5_1'), ('sky1', 'sky1'),
    ('dr02_1', 'door1_1'));
var
  I, Idx, Builtin: Integer;
  Data: PByte;
  Size: Cardinal;
  Stream: TMemoryStream;
  Level, Loaded: TQuakeLevel;
  Built: TStringStream;
  Stats: TBspBuildStats;
begin
  EnsureLevelThemes;
  Builtin := Length(LevelThemes);
  Check((Builtin = Length(BuiltInThemes)) and (IndoorThemeCount = 6) and (OutdoorThemeCount = 2),
    'the demo has the built-in themes only (6 indoor, 2 outdoor)');
  for I := 0 to High(Copies) do
  begin
    Data := Pak.GetData('textures/e1u1/' + Copies[I][0] + '.wal', Size);
    Stream := TMemoryStream.Create;
    Stream.WriteBuffer(Data^, Size);
    Pak.AddMemoryFile('textures/e9u9/' + Copies[I][1] + '.wal', Stream);
    { The same in "test" (the full game's number textures' folder) }
    Stream := TMemoryStream.Create;
    Stream.WriteBuffer(Data^, Size);
    Pak.AddMemoryFile('textures/test/' + Copies[I][1] + '.wal', Stream);
  end;
  EnsureLevelThemes;
  Check(ThemeIndex('test') = -1, 'the "test" texture folder is no theme');
  Idx := ThemeIndex('e9u9');
  Check((Idx = Builtin) and (Length(LevelThemes) = Builtin + 1), 'a full-game texture directory becomes a theme');
  if Idx >= 0 then
    Check((LevelThemes[Idx].Floor = 'e9u9/floor1_1') and (LevelThemes[Idx].Wall = 'e9u9/wall1_1') and
      (LevelThemes[Idx].Ceil = 'e9u9/ceil1_1') and (LevelThemes[Idx].Step = 'e9u9/step1_1') and
      (LevelThemes[Idx].Light = 'e9u9/lite1_1') and not LevelThemes[Idx].Outdoor and (IndoorThemeCount = 7),
      'its floor, wall, ceiling, step and light are picked by name and WAL flags (sky and doors skipped)');

  Level := MakeTestLevel;
  Loaded := TQuakeLevel.Create(3, 3);
  Built := TStringStream.Create('');
  try
    Level.Cell(2, 2)^.Theme := Idx;
    Level.Name := 'unittest_theme';
    BuildLevelBsp(Level, Stats).Free;
    Check(Stats.Faces > 0, 'a level with a discovered theme builds');
    Level.SaveToStream(Built);
    Built.Position := 0;
    Loaded.LoadFromStream(Built);
    Check(Loaded.Cell(2, 2)^.Theme = Idx, 'levels save theme names and load them back');
    { A file of other PAKs: themes by name, unknown ones fall back }
    Built.Free;
    Built := TStringStream.Create('{"width": 3, "height": 3, "rows": ["#", "# 0,128,0 0,128,1 #", "#"], ' +
      '"themes": ["grass", "nosuch"], "entities": []}');
    Loaded.LoadFromStream(Built);
    Check((Loaded.Cell(1, 1)^.Theme = ThemeIndex('grass')) and (Loaded.Cell(2, 1)^.Theme = 0),
      'theme names map to this game''s list (missing ones: the first theme)');
  finally
    Built.Free;
    Loaded.Free;
    Level.Free;
  end;
end;

{ Diagonal walls: a cell cut at 45 degrees, solid behind }
procedure TestLevelDiagonals;
const
  Mins: TVector3 = (X: -16; Y: -16; Z: -24);
  Maxs: TVector3 = (X: 16; Y: 16; Z: 32);
var
  Level, Loaded: TQuakeLevel;
  Bsp: TQuakeBsp;
  Col: TQuakeCollision;
  T: TQuakeTrace;
  X, Y, Diagonals: Integer;
  Stream: TMemoryStream;
  E: TLevelEntity;
  Report: TLevelGenReport;
  Seed: Cardinal;
  Solid: Integer;
  BMins, BMaxs: TVector3;
begin
  { A room (1..5, 1..4) with its north-east corner (5, 4) cut }
  Level := TQuakeLevel.Create(7, 6);
  try
    Level.Name := 'unittest_diagonal';
    for Y := 1 to 4 do
      for X := 1 to 5 do
        Level.SetOpen(X, Y, 0, 160);
    Check((Level.DiagonalCornerFor(5, 4) = 1) and (Level.DiagonalCornerFor(1, 1) = 3) and
      (Level.DiagonalCornerFor(3, 2) = 0), 'the editor picks the corner between two walls');
    Level.Cell(5, 4)^.Diagonal := 1;
    Check(Level.DiagonalSolidSide(5, 4, 0) and Level.DiagonalSolidSide(5, 4, 2) and
      not Level.DiagonalSolidSide(5, 4, 1), 'a north-east diagonal closes the east and north sides');
    Level.AddEntityAtCell('info_player_start', 2, 2);
    E := Level.AddEntityAtCell('item_health', 5, 4);
    Check((E.Origin.X < 5.5 * 64) and (E.Origin.Y < 4.5 * 64), 'an entity in a diagonal cell stands in its open half');
    Stream := TMemoryStream.Create;
    Loaded := TQuakeLevel.Create(3, 3);
    try
      Level.SaveToStream(Stream);
      Stream.Position := 0;
      Loaded.LoadFromStream(Stream);
      Check(Loaded.Cell(5, 4)^.Diagonal = 1, 'diagonal walls save and load');
    finally
      Loaded.Free;
      Stream.Free;
    end;

    RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Check(Bsp.LoadFromPak('maps/unittest_diagonal.bsp'), 'the diagonal level loads');
      Col := TQuakeCollision.Create(Bsp);
      try
        T := Col.BoxTrace(E.Origin, E.Origin, Vector3(-16, -16, -16), Vector3(16, 16, 16), 0, MASK_PLAYERSOLID);
        Check(not T.StartSolid, 'an entity in a diagonal cell is clear of the wall (its 32-unit box)');
      finally
        Col.Free;
      end;
      Check(((Bsp.PointContents(Vector3(5.8 * 64, 4.8 * 64, 64)) and CONTENTS_SOLID) <> 0) and
        ((Bsp.PointContents(Vector3(5.2 * 64, 4.2 * 64, 64)) and CONTENTS_SOLID) = 0),
        'behind the diagonal is solid, in front is open');
      Col := TQuakeCollision.Create(Bsp);
      try
        T := Col.BoxTrace(Vector3(4 * 64, 3 * 64, 40), Vector3(6 * 64, 5 * 64, 40), Mins, Maxs, 0, MASK_PLAYERSOLID);
        Check((T.Fraction < 1) and SameValue(T.Normal.X, -Sqrt(0.5), 0.01) and SameValue(T.Normal.Y, -Sqrt(0.5), 0.01) and
          SameValue(T.EndPos.X + T.EndPos.Y, (5.5 + 4.5) * 64 - 32, 0.3),
          'walking into the corner meets the 45-degree wall (the box touches it)');
      finally
        Col.Free;
      end;
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;

  Diagonals := 0;
  for Seed := 1 to 12 do
  begin
    Level := GenerateLevel(Seed, DefaultLevelGenOptions, Report);
    Inc(Diagonals, Report.Diagonals);
    Level.Free;
  end;
  Check(Diagonals > 0, 'random levels cut room corners with diagonal walls');

  { Round rooms: an ellipse, its staircase cut into 45-degree facets }
  Level := TQuakeLevel.Create(16, 14);
  try
    Level.CarveEllipse(2, 2, 12, 11, 0, 160, 0);
    Check(Level.Cell(7, 6)^.Solid = False, 'the middle of a round room is open');
    Check(Level.Cell(2, 2)^.Solid and Level.Cell(12, 11)^.Solid and Level.Cell(12, 2)^.Solid,
      'its rectangle''s corners stay solid');
    Diagonals := 0;
    for Y := 0 to Level.Height - 1 do
      for X := 0 to Level.Width - 1 do
        if Level.Cell(X, Y)^.Diagonal > 0 then
          Inc(Diagonals);
    Check(Diagonals >= 8, 'its staircase edges are cut with diagonal walls');
  finally
    Level.Free;
  end;
  Diagonals := 0;
  for Seed := 1 to 12 do
  begin
    Level := GenerateLevel(Seed, DefaultLevelGenOptions, Report);
    Inc(Diagonals, Report.RoundRooms);
    Level.Free;
  end;
  Check(Diagonals > 0, 'random levels have round rooms (reachable: the level check above)');

  { Every monster of the random levels starts clear of the brushes (its
    Quake 2 box; the tank's fills a cell) }
  Solid := 0;
  for Seed := 1 to 12 do
  begin
    Level := GenerateLevel(Seed, DefaultLevelGenOptions, Report);
    try
      Level.Name := 'unittest_monsters';
      RegisterLevelMap(Level);
      Bsp := TQuakeBsp.Create;
      Col := nil;
      try
        Bsp.LoadFromPak('maps/unittest_monsters.bsp');
        Col := TQuakeCollision.Create(Bsp);
        for E in Level.Entities do
          if Copy(E.EntClass, 1, 8) = 'monster_' then
          begin
            MonsterBoxSize(E.EntClass, BMins, BMaxs);
            if Col.BoxTrace(E.Origin, E.Origin, BMins, BMaxs, 0, MASK_MONSTERSOLID).StartSolid then
            begin
              Inc(Solid);
              Writeln('  seed ', Seed, ': ', E.EntClass, ' in solid at ', E.Origin.ToString);
            end;
          end;
      finally
        Col.Free;
        Bsp.Free;
      end;
    finally
      Level.Free;
    end;
  end;
  Check(Solid = 0, 'monsters of random levels start clear of walls, steps and diagonal walls');
end;

procedure TestLevelLiftsSwitches;
const
  Mins: TVector3 = (X: -16; Y: -16; Z: -24);
  Maxs: TVector3 = (X: 16; Y: 16; Z: 32);
var
  Level, Loaded: TQuakeLevel;
  Bsp: TQuakeBsp;
  Col: TQuakeCollision;
  T: TQuakeTrace;
  E: TQuakeEntity;
  X, Y, Plat, Button, Door: Integer;
  Stream: TMemoryStream;
begin
  { Room A (floor 0) with a 2-cell lift up to 128 and a button (channel 2);
    a door of channel 2 at x 5 into room B }
  Level := TQuakeLevel.Create(14, 8);
  try
    Level.Name := 'unittest_lifts';
    for Y := 1 to 6 do
    begin
      for X := 1 to 4 do
        Level.SetOpen(X, Y, 0, 256);
      for X := 6 to 11 do
        Level.SetOpen(X, Y, 0, 128);
    end;
    for Y := 3 to 4 do
    begin
      Level.SetOpen(5, Y, 0, 128);
      Level.Cell(5, Y)^.Door := True;
      Level.Cell(5, Y)^.Channel := 2;
    end;
    for Y := 1 to 2 do
    begin
      Level.Cell(1, Y)^.Lift := True;
      Level.Cell(1, Y)^.LiftTop := 128;
    end;
    Level.Cell(3, 5)^.Button := True;
    Level.Cell(3, 5)^.Channel := 2;
    Level.AddEntityAtCell('info_player_start', 2, 3);

    Stream := TMemoryStream.Create;
    Loaded := TQuakeLevel.Create(3, 3);
    try
      Level.SaveToStream(Stream);
      Stream.Position := 0;
      Loaded.LoadFromStream(Stream);
      Check(Loaded.Cell(1, 2)^.Lift and (Loaded.Cell(1, 2)^.LiftTop = 128) and Loaded.Cell(3, 5)^.Button and
        (Loaded.Cell(3, 5)^.Channel = 2) and Loaded.Cell(5, 3)^.Door and (Loaded.Cell(5, 3)^.Channel = 2),
        'lifts, buttons and switch channels save and load');
    finally
      Loaded.Free;
      Stream.Free;
    end;

    RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Check(Bsp.LoadFromPak('maps/unittest_lifts.bsp') and (Bsp.ModelCount = 4),
        'a door, a lift and a button: three brush models');
      Plat := -1; Button := -1; Door := -1;
      for E in Bsp.Entities do
        if E.ClassName = 'func_plat' then
          Plat := StrToIntDef(Copy(E.Model, 2, 9), -1)
        else
        if E.ClassName = 'func_button' then
        begin
          Button := StrToIntDef(Copy(E.Model, 2, 9), -1);
          Check((E.Target = 'switch2') and SameValue(E.Angle, -2), 'the button fires its channel, pressed down');
        end else
        if E.ClassName = 'func_door' then
        begin
          Door := StrToIntDef(Copy(E.Model, 2, 9), -1);
          Check((E.TargetName = 'switch2') and SameValue(E.GetFloat('wait', 0), -1),
            'the channel''s door waits for its button and stays open');
        end;
      E := Bsp.FindEntity('func_plat');
      Check((Plat > 0) and (Button > 0) and (Door > 0) and (E <> nil) and (E.GetInt('height', 0) = 130),
        'the lift goes from 128 down to just under the floor');
      Col := TQuakeCollision.Create(Bsp);
      try
        { The lift model is built up: a slab with its top at 128 }
        T := Col.BoxTrace(Vector3(96, 96, 200), Vector3(96, 96, 0), Mins, Maxs, Bsp.Models[Plat].HeadNode,
          MASK_PLAYERSOLID);
        Check((T.Fraction < 1) and SameValue(T.EndPos.Z, 128 + 24, 0.2), 'the lift slab is solid at its top');
        { The button pedestal (40 high) in the middle of its cell }
        T := Col.BoxTrace(Vector3(160, 352, 25), Vector3(250, 352, 25), Mins, Maxs, Bsp.Models[Button].HeadNode,
          MASK_PLAYERSOLID);
        Check((T.Fraction < 1) and SameValue(T.EndPos.X, 224 - 12 - 16, 0.2), 'the button pedestal is solid');
      finally
        Col.Free;
      end;
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
end;

procedure TestLevelLightStyles;
var
  Level: TQuakeLevel;
  Bsp: TQuakeBsp;
  MapName: String;
  I, K, Flicker, Switch, Plain: Integer;
  Ent: TQuakeEntity;
  Report: TLevelGenReport;
  Styled: Integer;
  E: TLevelEntity;
begin
  { A flickering light (style 1) at one end, a switchable one (a
    targetname: style 32) at the other }
  Level := MakeTestLevel;
  try
    Level.Name := 'unittest_styles';
    Level.AddEntityAtCell('light', 4, 5).SetKey('style', '1');
    Level.Entities.Last.SetKey('light', '250');
    Level.AddEntityAtCell('light', 7, 2).SetKey('targetname', 'lamp');
    Level.Entities.Last.SetKey('light', '250');
    MapName := RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Bsp.LoadFromPak('maps/' + MapName + '.bsp');
      Flicker := 0;
      Switch := 0;
      Plain := 0;
      for I := 0 to Bsp.FaceCount - 1 do
        for K := 0 to 3 do
          case Bsp.Faces[I].Styles[K] of
            1: Inc(Flicker);
            32: Inc(Switch);
            0: Inc(Plain);
          end;
      Check((Flicker > 0) and (Switch > 0) and (Plain > Flicker) and (Plain > Switch),
        'compiled lightmaps have blocks for the flickering (style 1) and switchable (style 32) lights');
      Ent := nil;
      for I := 0 to Bsp.Entities.Count - 1 do
        if Bsp.Entities[I].TargetName = 'lamp' then
          Ent := Bsp.Entities[I];
      Check((Ent <> nil) and (Ent.GetInt('style') = 32), 'a light with a targetname gets style 32 (like qrad)');
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
  { Random levels: some rooms flicker }
  Styled := 0;
  for I := 1 to 6 do
  begin
    Level := GenerateLevel(I, DefaultLevelGenOptions, Report);
    try
      for E in Level.Entities do
        if (E.EntClass = 'light') and (E.Key('style') <> '') then
        begin
          Inc(Styled);
          Break;
        end;
    finally
      Level.Free;
    end;
  end;
  Check(Styled >= 2, 'random levels have rooms with flickering or pulsing lights');
end;

{ Doorways (tinted by their key) and corridors get lights of their own }
procedure TestLevelPassageLights;
const
  NX: array[0..3] of Integer = (1, -1, 0, 0);
  NY: array[0..3] of Integer = (0, 0, 1, -1);
var
  Level: TQuakeLevel;
  Report: TLevelGenReport;
  Seed: Cardinal;
  X, Y, D: Integer;
  C, N: PLevelCell;
  DoorsOk, KeysOk, CellsOk: Boolean;
  KeyDoorSides, DoorLights, CorridorLights: Integer;

  function LightWithin(const CX, CY: Integer; const Range: Single; const Tinted: Boolean): Boolean;
  var
    E: TLevelEntity;
    P: TVector3;
  begin
    P := Level.CellFloorCenter(CX, CY);
    for E in Level.Entities do
      if (E.EntClass = 'light') and (Sqr(E.Origin.X - P.X) + Sqr(E.Origin.Y - P.Y) <= Sqr(Range)) and
         ((not Tinted) or (E.Key('_color') <> '')) then
        Exit(True);
    Result := False;
  end;

begin
  DoorsOk := True;
  KeysOk := True;
  CellsOk := True;
  KeyDoorSides := 0;
  DoorLights := 0;
  CorridorLights := 0;
  for Seed := 1 to 12 do
  begin
    Level := GenerateLevel(Seed, DefaultLevelGenOptions, Report);
    try
      Inc(DoorLights, Report.DoorLights + Report.DoorSideLights);
      Inc(CorridorLights, Report.CorridorLights);
      for Y := 1 to Level.Height - 2 do
        for X := 1 to Level.Width - 2 do
        begin
          C := Level.Cell(X, Y);
          if C^.Solid then
            Continue;
          if (not C^.Door) and (not C^.Sky) and not LightWithin(X, Y, 288, False) then
          begin
            CellsOk := False;
            Writeln('  seed ', Seed, ': cell ', X, ' ', Y, ' far from every light');
          end;
          if (not C^.Door) or C^.SecretDoor then
            Continue;
          for D := 0 to 3 do
          begin
            N := Level.Cell(X + NX[D], Y + NY[D]);
            if N^.Solid or N^.Door or N^.Sky or N^.Window then
              Continue;
            if not LightWithin(X + NX[D], Y + NY[D], 96, False) then
            begin
              DoorsOk := False;
              Writeln('  seed ', Seed, ': door ', X, ' ', Y, ' dark on side ', D);
            end;
            if C^.Key <> 0 then
            begin
              Inc(KeyDoorSides);
              if not LightWithin(X + NX[D], Y + NY[D], 96, True) then
              begin
                KeysOk := False;
                Writeln('  seed ', Seed, ': key door ', X, ' ', Y, ' without a tinted light on side ', D);
              end;
            end;
          end;
        end;
    finally
      Level.Free;
    end;
  end;
  Check(DoorsOk and (DoorLights > 0), 'random levels: a light within 96 units of each side of every door');
  Check(KeysOk and (KeyDoorSides > 0), 'key doors have lights tinted by their key on both sides');
  Check(CellsOk and (CorridorLights > 0), 'random levels: corridors get lights, no open cell far from a light');
end;

procedure TestLevelSecretDoors;
var
  Level, Loaded: TQuakeLevel;
  Report: TLevelGenReport;
  Bsp: TQuakeBsp;
  Ent: TQuakeEntity;
  I: Integer;
  MapName: String;
  Stream: TMemoryStream;
begin
  Level := GenerateLevel(3, DefaultLevelGenOptions, Report);
  try
    Check((Report.SecretDoorX >= 0) and Level.Cell(Report.SecretDoorX, Report.SecretDoorY)^.Door and
      Level.Cell(Report.SecretDoorX, Report.SecretDoorY)^.SecretDoor,
      'random level 3 hides its secret passage behind a secret door');
    Stream := TMemoryStream.Create;
    Loaded := TQuakeLevel.Create(3, 3);
    try
      Level.SaveToStream(Stream);
      Stream.Position := 0;
      Loaded.LoadFromStream(Stream);
      Check(Loaded.Cell(Report.SecretDoorX, Report.SecretDoorY)^.SecretDoor, 'secret doors survive the level JSON');
    finally
      Loaded.Free;
      Stream.Free;
    end;
    MapName := RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Bsp.LoadFromPak('maps/' + MapName + '.bsp');
      Ent := Bsp.FindEntity('func_door_secret');
      Check((Ent <> nil) and (Copy(Ent.Model, 1, 1) = '*') and (Ent.SpawnFlags = 4) and
        (Ent.GetInt('wait') = -1) and (Ent.TargetName = ''),
        'it compiles into a func_door_secret: shootable (no targetname), down first, stays open');
      I := 0;
      for Ent in Bsp.Entities do
        if Ent.ClassName = 'func_door' then
          Inc(I);
      Check(I > 0, 'the other doors stay func_doors');
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
end;

procedure TestLevelNodeFaces;
var
  Level: TQuakeLevel;
  Report: TLevelGenReport;
  Stats: TBspBuildStats;
  Bsp: TQuakeBsp;
  MapName: String;
  I, K, Listed, Wrong: Integer;
begin
  { Other Quake 2 engines draw a world face only from a node on its plane:
    every face of a level without ladders has one, and the faces a node
    lists lie on its plane }
  Level := MakeTestLevel;
  try
    Level.Name := 'unittest_nodefaces';
    BuildLevelBsp(Level, Stats).Free;
    Check(Stats.LooseFaces = 0, 'every world face of a compiled level sits on a node (Quake 2 renderers draw them)');
  finally
    Level.Free;
  end;
  Level := GenerateLevel(3, DefaultLevelGenOptions, Report);
  try
    MapName := RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Bsp.LoadFromPak('maps/' + MapName + '.bsp');
      Listed := 0;
      Wrong := 0;
      for I := 0 to High(Bsp.Nodes) do
        for K := Bsp.Nodes[I].FirstFace to Bsp.Nodes[I].FirstFace + Bsp.Nodes[I].NumFaces - 1 do
        begin
          Inc(Listed);
          if Bsp.Faces[K].PlaneId <> Bsp.Nodes[I].PlaneNum then
            Inc(Wrong);
        end;
      Check((Wrong = 0) and (Listed = Bsp.Models[0].NumFaces),
        Format('random level 3: its nodes list %d of %d world faces, all on their planes', [Listed, Bsp.Models[0].NumFaces]));
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
end;

procedure TestLevelAmbushes;
var
  Level: TQuakeLevel;
  Report: TLevelGenReport;
  E, Trig: TLevelEntity;
  Bsp: TQuakeBsp;
  Ent: TQuakeEntity;
  I, Dormant, ModelIdx: Integer;
  MapName: String;
  Lo, Hi, P: TVector3;
begin
  Level := GenerateLevel(3, DefaultLevelGenOptions, Report);
  try
    Dormant := 0;
    Trig := nil;
    for E in Level.Entities do
    begin
      if (E.Key('targetname') = 'ambush1') and (Copy(E.EntClass, 1, 8) = 'monster_') and
         (E.Key('spawnflags') = '2') then
        Inc(Dormant);
      if (E.EntClass = 'trigger_once') and (E.Key('target') = 'ambush1') then
        Trig := E;
    end;
    Check((Report.Ambushes > 0) and (Report.AmbushMonsters >= Report.Ambushes) and (Dormant > 0) and (Trig <> nil),
      'random level 3 has ambushes: monsters with spawnflag 2 woken by a trigger_once over the room');
    MapName := RegisterLevelMap(Level);
    Bsp := TQuakeBsp.Create;
    try
      Bsp.LoadFromPak('maps/' + MapName + '.bsp');
      Ent := nil;
      for I := 0 to Bsp.Entities.Count - 1 do
        if (Bsp.Entities[I].ClassName = 'trigger_once') and (Bsp.Entities[I].Target = 'ambush1') then
          Ent := Bsp.Entities[I];
      ModelIdx := -1;
      if Ent <> nil then
        ModelIdx := StrToIntDef(Copy(Ent.Model, 2, MaxInt), -1);
      Check((Ent <> nil) and (Copy(Ent.Model, 1, 1) = '*') and (ModelIdx > 0) and
        (ModelIdx < Bsp.ModelCount) and not Ent.HasField('mins') and not Ent.HasField('origin'),
        'the compiled map has the ambush trigger as a brush model (a real Quake 2 trigger)');
      if (Ent <> nil) and (ModelIdx > 0) and (ModelIdx < Bsp.ModelCount) and (Trig <> nil) then
      begin
        Lo := Bsp.Models[ModelIdx].Mins;
        Hi := Bsp.Models[ModelIdx].Maxs;
        P := Trig.Origin + Vector3(0, 0, 32);
        Check((P.X > Lo.X) and (P.X < Hi.X) and (P.Y > Lo.Y) and (P.Y < Hi.Y) and (P.Z > Lo.Z) and (P.Z < Hi.Z) and
          (Hi.X - Lo.X >= 64) and SameValue(Hi.Z - Lo.Z, 256, 0.5), 'the trigger model covers the room');
      end;
    finally
      Bsp.Free;
    end;
  finally
    Level.Free;
  end;
end;

procedure TestLevelGen;
const
  Mins: TVector3 = (X: -16; Y: -16; Z: -24);
  Maxs: TVector3 = (X: 16; Y: 16; Z: 32);
var
  Level: TQuakeLevel;
  Report: TLevelGenReport;
  Seed: Cardinal;
  AllOk, Same: Boolean;
  Start: TLevelEntity;
  E: TLevelEntity;
  SX, SY, KX, KY, Monsters, Lifts, Switches, Doors, Pools, KeyDoors, Slime, Teleporters: Integer;
  Ladders, Lava, Outdoor, RX, RY, Vaults: Integer;
  Ok1: Boolean;
  KeyOk: Boolean;
  A, B: TMemoryStream;
  Bsp: TQuakeBsp;
  Col: TQuakeCollision;
  T: TQuakeTrace;
  P: TVector3;
begin
  AllOk := True;
  Lifts := 0;
  Switches := 0;
  Doors := 0;
  Pools := 0;
  KeyDoors := 0;
  Slime := 0;
  Teleporters := 0;
  Ladders := 0;
  Lava := 0;
  Outdoor := 0;
  Vaults := 0;
  KeyOk := True;
  for Seed := 1 to 12 do
  begin
    Level := GenerateLevel(Seed, DefaultLevelGenOptions, Report);
    Inc(Lifts, Report.Lifts);
    Inc(Switches, Report.Switches);
    Inc(Doors, Report.Doors);
    Inc(Pools, Report.Pools);
    Inc(KeyDoors, Report.KeyDoors);
    Inc(Slime, Report.SlimePools);
    Inc(Teleporters, Report.Teleporters);
    Inc(Ladders, Report.Ladders);
    Inc(Lava, Report.LavaPools);
    Inc(Outdoor, Report.OutdoorRooms);
    try
      Start := nil;
      Monsters := 0;
      for E in Level.Entities do
      begin
        if E.EntClass = 'info_player_start' then
          Start := E;
        if Copy(E.EntClass, 1, 8) = 'monster_' then
          Inc(Monsters);
      end;
      if Start = nil then
      begin
        AllOk := False;
        Writeln('  seed ', Seed, ': no player start');
        Continue;
      end;
      Level.CellAt(Start.Origin, SX, SY);
      { The key hunt: one key opens the exit (its key on the near side of
        the exit's doors), or the red key (reachable with every locked door
        shut) opens the vault of the blue key }
      if Report.KeyDoors > 0 then
      begin
        KX := -1;
        RX := -1;
        for E in Level.Entities do
          if E.EntClass = 'key_blue_key' then
            Level.CellAt(E.Origin, KX, KY)
          else
          if E.EntClass = 'key_red_key' then
            Level.CellAt(E.Origin, RX, RY);
        if Report.KeyDoors = 1 then
          Ok1 := (KX >= 0) and (RX < 0) and ReachableWithLockedDoors(Level, SX, SY, KX, KY)
        else
        begin
          Ok1 := (KX >= 0) and (RX >= 0) and ReachableWithLockedDoors(Level, SX, SY, RX, RY, [1, 2]) and
            not ReachableWithLockedDoors(Level, SX, SY, KX, KY, [1, 2]) and
            ReachableWithLockedDoors(Level, SX, SY, KX, KY, [1]);
          Inc(Vaults);
        end;
        if (not Ok1) or (Seed mod 2 <> 0) then
        begin
          KeyOk := False;
          Writeln('  seed ', Seed, ': keys (', Report.KeyDoors, ') blue at ', KX, ' ', KY, ' red at ', RX, ' ', RY,
            ' in the wrong order');
        end;
      end;
      if (Report.Rooms < 6) or (Monsters < 5) or (UnreachableCells(Level, SX, SY) > 0) or
         (Level.Entities.Count < 20) then
      begin
        AllOk := False;
        Writeln('  seed ', Seed, ': rooms ', Report.Rooms, ' monsters ', Monsters, ' unreachable ',
          UnreachableCells(Level, SX, SY));
      end;
    finally
      Level.Free;
    end;
  end;
  Check(AllOk, 'random levels: 6+ rooms, monsters, every open cell reachable from the start');
  Check((Lifts > 0) and (Switches > 0) and (Doors > 0) and (Pools > 0),
    'random levels have lifts, exit switches, doors and pools');
  Check((KeyDoors > 0) and KeyOk, 'even seeds lock the exit with a blue key reachable with the doors shut');
  Check(Vaults > 0, 'some levels keep the blue key in a vault behind red doors, its red key in the open');
  Check((Slime > 0) and (Teleporters > 0), 'random levels have slime pits and secret room teleporters');
  Check((Ladders > 0) and (Lava > 0) and (Outdoor > 0), 'random levels have ladders, lava pits and outdoor rooms (all reachable)');

  { The same seed makes the same level }
  A := TMemoryStream.Create;
  B := TMemoryStream.Create;
  try
    Level := GenerateLevel(5);
    Level.SaveToStream(A);
    Level.Free;
    Level := GenerateLevel(5);
    Level.SaveToStream(B);
    Level.Free;
    Same := (A.Size = B.Size) and CompareMem(A.Memory, B.Memory, A.Size);
    Check(Same, 'a seed always makes the same level');
  finally
    A.Free;
    B.Free;
  end;

  { rand<seed> maps are generated on demand, the player stands at the start }
  Bsp := TQuakeBsp.Create;
  try
    Check(Bsp.LoadFromPak('maps/' + RandomMapName(7) + '.bsp'), 'rand7 is generated when loaded');
    Col := TQuakeCollision.Create(Bsp);
    try
      P := Bsp.FindEntity('info_player_start').Origin;
      T := Col.BoxTrace(P, P - Vector3(0, 0, 500), Mins, Maxs, 0, MASK_PLAYERSOLID);
      Check((not T.StartSolid) and (T.Fraction < 1) and (T.Normal.Z > 0.9) and (Abs(T.EndPos.Z - P.Z) < 2),
        'the player starts on a floor of the random level');
    finally
      Col.Free;
    end;
  finally
    Bsp.Free;
  end;
end;

procedure TestMapLevelUrl;
var
  Level: TQuakeLevel;
  Map: TQuakeMap;
  Maps: TStringList;
  Faces: Integer;
  C: TComponent;
  I: Integer;
  Preview: TCastleTransform;
  Found, Found2: TQuakeEntityTransform;
  Json: String;
begin
  { What the CGE editor shows: a level file through TQuakeMap.LevelUrl, a
    random level through MapName }
  Level := MakeTestLevel;
  try
    Level.SaveToFile('castle-config:/levels/unittest_map.json');
  finally
    Level.Free;
  end;
  Map := TQuakeMap.Create(nil);
  try
    Map.PakUrl := 'castle-data:/paks/quake2_demo.pak';
    Map.LevelUrl := 'castle-config:/levels/unittest_map.json';
    Check((Map.Bsp <> nil) and (Map.FaceCount > 0) and (Map.EntityCount >= 3),
      'TQuakeMap.LevelUrl builds a level of the editor (its 3 entities and worldspawn)');
    Map.MapName := RandomMapName(3);
    Check((Map.Bsp <> nil) and (Map.Bsp.MapName = 'rand3') and (Map.FaceCount > 100),
      'TQuakeMap.MapName rand3 shows random level 3');
    Maps := Map.AvailableMaps;
    try
      Check((Maps.IndexOf('demo1') >= 0) and (Maps.IndexOf('demo2') >= 0) and
        (Maps.IndexOf('demo3') >= 0), 'the editor''s MapName list has the demo maps');
    finally
      Maps.Free;
    end;
    Faces := Map.FaceCount;
    Map.ReloadMap;
    Check((Map.Bsp <> nil) and (Map.FaceCount = Faces), 'Reload Map rebuilds the same map');
    { Saving the design keeps only TQuakeMap's properties: the generated
      world, movers and previews are not written }
    Json := ComponentToString(Map);
    Check((Pos('"World"', Json) = 0) and (Pos('Mover', Json) = 0) and (Pos('"Children"', Json) = 0),
      'saving a design with a TQuakeMap does not write its generated children');
    { Entities selectable in the editor: one TQuakeEntityTransform each,
      with the entity's keys }
    Map.MapName := 'demo1';
    Map.PreviewMarkers := True;
    Map.PreviewEntities := True;
    Found := nil;
    Found2 := nil;
    Preview := nil;
    for I := 0 to Map.Count - 1 do
      if Map[I].Name = 'EntityPreview' then
        Preview := Map[I];
    if Preview <> nil then
      for I := 0 to Preview.Count - 1 do
      begin
        C := Preview[I];
        if (C is TQuakeEntityTransform) and (TQuakeEntityTransform(C).EntityClass = 'info_player_start') then
          Found := TQuakeEntityTransform(C)
        else
        if (C is TQuakeEntityTransform) and (Copy(TQuakeEntityTransform(C).EntityClass, 1, 8) = 'monster_') then
          Found2 := TQuakeEntityTransform(C);
      end;
    Check((Found <> nil) and (Found.Fields.Values['classname'] = 'info_player_start') and
      (Found.Fields.Values['origin'] <> '') and (Found.EntityIndex > 0) and (Found.Count = 1),
      'a player start marker shows its keys in the editor');
    Check((Found2 <> nil) and (Found2.Count = 1) and
      ((Found2.Fields.IndexOfName('spawnflags') >= 0) = (Found2.SpawnFlags <> 0)),
      'a previewed monster holds its model and keys');
    Json := ComponentToString(Map);
    Check((Pos('TQuakeEntityTransform', Json) = 0) and (Pos('"Children"', Json) = 0) and (Pos('"PreviewMarkers" : true', Json) > 0),
      'previews are not saved either (only the PreviewMarkers switch)');
  finally
    Map.Free;
  end;
end;

procedure TestTurret;
var
  L: TTurretLimits;
  P, Y, DP, DY: Single;
  Off, F, R, U, Fwd: TVector3;
begin
  { g_turret.c defaults and angle rules }
  L := TurretLimits(0, 0, 0, 0);
  Check(SameValue(L.Pos1Pitch, 30) and SameValue(L.Pos2Pitch, -30) and SameValue(L.Pos2Yaw, 360),
    'turret limits default to pitch -30..30, yaw 0..360');
  QuakeVecToAngles(Vector3(1, 0, 1), P, Y);
  Check(SameValue(P, -45) and SameValue(Y, 0), 'vectoangles: up is negative pitch');
  QuakeVecToAngles(Vector3(0, -1, 0), P, Y);
  Check(SameValue(Y, 270), 'vectoangles: -Y is yaw 270');
  P := -60; Y := 0;
  TurretClampAngles(P, Y, L);
  Check(SameValue(P, -30), 'turret aims at most 30 degrees up');
  P := 0; Y := 100;
  TurretClampAngles(P, Y, TurretLimits(0, 0, 0, 90));
  Check(SameValue(Y, 90), 'turret yaw clamped to maxyaw');
  P := 0; Y := 350;
  TurretClampAngles(P, Y, TurretLimits(0, 0, 0, 90));
  Check(SameValue(Y, 0), 'turret yaw clamped to the nearer limit');
  TurretStep(0, 350, 0, 10, 5, DP, DY);
  Check(SameValue(DY, 5) and SameValue(DP, 0), 'turret turns the short way, at its speed');
  { Muzzle along forward / right / up }
  Off := TurretMuzzle(TVector3.Zero, 0, 90, Vector3(32, 0, 8));
  Check(TVector3.Equals(Off, Vector3(0, 32, 8), 0.001), 'turret muzzle turns with the breach');
  { The driver's seat }
  Off := TurretDriverOffset(Vector3(-40, 0, 0), TVector3.Zero);
  Check(SameValue(Off.X, 40) and SameValue(Off.Y, 180) and SameValue(Off.Z, 0), 'turret driver offset');
  Check(TVector3.Equals(TurretDriverOrigin(TVector3.Zero, 0, 90, Off, 0), Vector3(0, -40, 0), 0.001),
    'turret driver turns with the breach');
  Check(SameValue(TurretDriverOrigin(TVector3.Zero, 10, 0, Off, 0).Z, 7), 'turret driver rises when the gun dips');
  Check(SameValue(SnapToEights(1.07), 1.125) and SameValue(SnapToEights(-1.07), -1.125), 'SnapToEights');
  { The brush is drawn with the breach's angles }
  QuakeAngleVectors(30, 90, F, R, U);
  Fwd := RotatePointAroundAxis(TurretRotation(30, 90), Vector3(1, 0, 0));
  Check(TVector3.Equals(Fwd, QuakeToCge(F), 0.001), 'turret rotation matches AngleVectors');
end;

procedure TestModelLightStyles;
var
  Bsp: TQuakeBsp;
  Samples: TLightPointSamples;
  P, Found: TVector3;
  X, Y, Z, K, Style: Integer;
  Lit, Dark: TVector3;
begin
  Bsp := TQuakeBsp.Create;
  try
    if not Bsp.LoadFromPak('maps/demo1.bsp') then
    begin
      Check(False, 'load demo1 for light styles');
      Exit;
    end;
    { A point whose floor has a light style other than 0, with some light }
    Style := -1;
    Found := TVector3.Zero;
    X := Trunc(Bsp.Models[0].Mins.X);
    while (X < Bsp.Models[0].Maxs.X) and (Style < 0) do
    begin
      Y := Trunc(Bsp.Models[0].Mins.Y);
      while (Y < Bsp.Models[0].Maxs.Y) and (Style < 0) do
      begin
        Z := Trunc(Bsp.Models[0].Mins.Z);
        while (Z < Bsp.Models[0].Maxs.Z) and (Style < 0) do
        begin
          P := Vector3(X, Y, Z);
          if Bsp.LightPointStyles(P, Samples) then
            for K := 1 to Samples.Count - 1 do
              if (Samples.Styles[K] <> 0) and (Samples.Colors[K].Length > 0.05) then
              begin
                Style := Samples.Styles[K];
                Found := P;
                Break;
              end;
          Z := Z + 48;
        end;
        Y := Y + 48;
      end;
      X := X + 48;
    end;
    Check(Style > 0, 'demo1 has floors lit by a second light style');
    if Style <= 0 then
      Exit;
    Lighting.SetMap(Bsp);
    try
      Lighting.Update(0.1);
      Lit := Lighting.SampleLight(QuakeToCge(Found));
      { Switch that style off ('a' = 0): models there get darker (R_LightPoint) }
      Lighting.SetStyle(Style, 'a');
      Lighting.Update(0.1);
      Dark := Lighting.SampleLight(QuakeToCge(Found));
      Check((Dark.X + Dark.Y + Dark.Z) < (Lit.X + Lit.Y + Lit.Z) - 0.05,
        Format('a model under light style %d darkens when it is switched off', [Style]));
    finally
      Lighting.SetMap(nil);
    end;
  finally
    Bsp.Free;
  end;
end;

procedure TestNearestLights;
var
  L: TQuakeLighting;
  World: TQuakeWorldLights;
  Model: TQuakeSurfaceLights;
  I, Count: Integer;
  Farthest: Single;
begin
  L := TQuakeLighting.Create;
  try
    { Ten lights of radius 100 along X, 50 .. 500 away }
    for I := 1 to 10 do
      L.AddLight(Vector3(I * 50, 0, 0), 100, Vector3(1, 1, 1));
    Count := L.NearestLights(TVector3.Zero, World);
    Farthest := 0;
    for I := 0 to Count - 1 do
      Farthest := Max(Farthest, World[I].Position.X);
    Check((Count = MaxWorldLights) and SameValue(Farthest, MaxWorldLights * 50),
      Format('the world gets the %d nearest of 10 dynamic lights', [MaxWorldLights]));
    Count := L.NearestLights(TVector3.Zero, Model);
    Farthest := 0;
    for I := 0 to Count - 1 do
      Farthest := Max(Farthest, Model[I].Position.X);
    Check((Count = MaxSurfaceLights) and SameValue(Farthest, MaxSurfaceLights * 50),
      'a model gets its 4 nearest dynamic lights');
    L.MaxLights := 2;
    Check((L.NearestLights(TVector3.Zero, World) = 2) and (L.NearestLights(TVector3.Zero, Model) = 2),
      'the Dynamic Lights option limits both');
    L.MaxLights := 0;
    Check(L.NearestLights(TVector3.Zero, World) = 0, 'Dynamic Lights off draws none');
  finally
    L.Free;
  end;
end;

procedure TestAutoRenderScale;
var
  A: TAutoRenderScale;
  I: Integer;
  Changed: Boolean;

  { Frames of Seconds for Duration seconds; True if the scale changed }
  function Run(const Seconds, Duration: Double): Boolean;
  var
    T: Double;
  begin
    Result := False;
    T := 0;
    while T < Duration do
    begin
      if A.AddFrame(Seconds) then
        Result := True;
      T := T + Seconds;
    end;
  end;

begin
  A := TAutoRenderScale.Create;
  try
    A.MaxScale := 100;
    Check(not Run(1 / 60, 10) and (A.Scale = 100), 'auto render scale: 60 fps keeps full resolution');
    A.Reset;
    Changed := Run(1 / 20, 2.1);
    Check(Changed and (A.Scale = 90), 'auto render scale: 2 s at 20 fps steps down to 90 %');
    Run(1 / 20, 30);
    Check(A.Scale = AutoScaleMin, 'auto render scale: never below 50 %');
    { Hitches (a map load) are not the frame rate }
    A.Reset;
    for I := 1 to 20 do
      A.AddFrame(1.0);
    Check(A.Scale = AutoScaleMin, 'auto render scale: long hitches change nothing');
    Run(1 / 100, 120);
    Check(A.Scale = 100, 'auto render scale: steps back up to full resolution when frames are fast');
    { Fast again right after a step down: the scale that was too slow is not
      tried again before AutoScaleRetryDelay }
    A.Reset;
    Run(1 / 20, 2.1);
    Check(A.Scale = 90, 'auto render scale: down to 90 % again');
    Run(1 / 100, 10);
    Check(A.Scale = 90, 'auto render scale: no retry of the too slow scale at once');
    Run(1 / 100, AutoScaleRetryDelay);
    Check(A.Scale = 100, 'auto render scale: retried after the delay');
    A.MaxScale := 70;
    Check(A.Scale = 70, 'auto render scale: never above the Render Scale option');
  finally
    A.Free;
  end;
end;

procedure TestParticleDensity;
var
  M: TQuakeParticleManager;
  Parent: TCastleTransform;
  I, Full: Integer;
begin
  Parent := TCastleTransform.Create(nil);
  M := TQuakeParticleManager.Create;
  try
    M.SetParent(Parent);
    for I := 1 to 8 do
      M.SpawnImpact(TVector3.Zero, Vector3(0, 1, 0));
    Full := M.ParticleCount;
    M.Clear;
    M.Density := 0.25;
    for I := 1 to 8 do
      M.SpawnImpact(TVector3.Zero, Vector3(0, 1, 0));
    Check((Full > 0) and (M.ParticleCount = Full div 4),
      Format('particles at 25 %%: %d of %d', [M.ParticleCount, Full]));
    M.Clear;
    M.Density := 0;
    M.SpawnImpact(TVector3.Zero, Vector3(0, 1, 0));
    Check(M.ParticleCount = 0, 'particles at 0 %: none');
    M.SetParent(nil);
  finally
    M.Free;
    Parent.Free;
  end;
end;

procedure TestWaterView;

  function Rect(const X0, Y0, X1, Y1, Z: Single): TWaterRect;
  begin
    Result.MinX := X0; Result.MinY := Y0; Result.MaxX := X1; Result.MaxY := Y1; Result.Z := Z;
  end;

var
  Rects: TWaterRectList;
  R: TWaterRect;
  Bsp: TQuakeBsp;
  NearIdx: TInt32List;
  I: Integer;
  AllAt: Boolean;
begin
  { Side by side with the same extent: one; an L shape stays two; a face
    and its back (the same bounds) one; another height apart }
  Rects := [Rect(0, 0, 64, 64, 10), Rect(64, 0, 128, 64, 10), Rect(0, 64, 64, 128, 10),
    Rect(0, 0, 64, 64, 10), Rect(0, 0, 64, 64, 50)];
  MergeWaterRects(Rects);
  Check(Length(Rects) = 3, Format('water rectangles merge only where exact (%d)', [Length(Rects)]));
  AllAt := False;
  for I := 0 to High(Rects) do
    if SameValue(Rects[I].MinX, 0) and SameValue(Rects[I].MaxX, 128) and SameValue(Rects[I].MaxY, 64) then
      AllAt := True;
  Check(AllAt, 'two rectangles side by side become one');
  R := Rect(0, 0, 64, 64, 10);
  Check(SameValue(WaterRectDistance(R, Vector3(32, 32, 74)), 64, 0.001) and
    SameValue(WaterRectDistance(R, Vector3(64 + 30, 32, 50)), 50, 0.001),
    'distance to a water rectangle');
  NearIdx := NearestWaterRects([Rect(1000, 0, 1064, 64, 0), Rect(0, 0, 64, 64, 0), Rect(200, 0, 264, 64, 0)],
    Vector3(0, 0, 10), 2);
  try
    Check((NearIdx.Count = 2) and (NearIdx[0] = 1) and (NearIdx[1] = 2), 'the nearest water rectangles first');
  finally
    NearIdx.Free;
  end;

  { demo1's water: translucent, at -252 and -112, horizontal }
  Bsp := TQuakeBsp.Create;
  try
    if Bsp.LoadFromPak('maps/demo1.bsp') then
    begin
      Rects := WaterSurfaceRects(Bsp);
      AllAt := Length(Rects) > 0;
      for I := 0 to High(Rects) do
        AllAt := AllAt and (SameValue(Rects[I].Z, -252, 1) or SameValue(Rects[I].Z, -112, 1)) and
          (Rects[I].MaxX > Rects[I].MinX) and (Rects[I].MaxY > Rects[I].MinY);
      Check(AllAt, Format('demo1 has %d water surfaces at -252 / -112', [Length(Rects)]));
    end;
  finally
    Bsp.Free;
  end;
end;

procedure TestFog;
var
  Ent: TQuakeEntity;
  On, Off, Back: TQuakeFog;
  State: TQuakeFogState;
  I: Integer;
begin
  Ent := TQuakeEntity.Create;
  try
    Ent.SetField('classname', 'trigger_fog');
    Ent.SetField('fog_density', '0.05');
    Ent.SetField('fog_color', '0.2 0.4 0.6');
    Ent.SetField('fog_sky_factor', '0.5');
    Ent.SetField('fog_density_off', '0.01');
    Ent.SetField('heightfog_density', '0.1');
    Ent.SetField('heightfog_end_dist', '1024');
    On := FogFromEntity(Ent);
    Off := FogFromEntity(Ent, True);
    Check(SameValue(On.Density, 0.05, 0.00001) and SameValue(On.Color.Y, 0.4, 0.00001) and SameValue(On.SkyFactor, 0.5, 0.00001) and
      SameValue(On.HeightDensity, 0.1, 0.00001) and SameValue(On.HeightEndDist, 1024, 0.00001) and On.Visible,
      'fog keys of an entity');
    Check(SameValue(Off.Density, 0.01, 0.00001) and Off.Color.IsZero and SameValue(Off.HeightDensity, 0, 0.00001),
      'the fog keys'' _off twins, missing ones 0');
  finally
    Ent.Free;
  end;
  Check(not Default(TQuakeFog).Visible, 'no fog without a density');
  { AFFECT_FOG keeps the height fog, AFFECT_HEIGHTFOG the fog }
  Check(SameValue(MergeFog(Off, On, FOG_AFFECT_FOG).Density, 0.05, 0.00001) and
    SameValue(MergeFog(Off, On, FOG_AFFECT_FOG).HeightDensity, 0, 0.00001) and
    SameValue(MergeFog(Off, On, FOG_AFFECT_HEIGHTFOG).Density, 0.01, 0.00001) and
    SameValue(MergeFog(Off, On, FOG_AFFECT_HEIGHTFOG).HeightDensity, 0.1, 0.00001),
    'trigger_fog changes only the fog parts its spawnflags name');
  { A transition over 0.5 s }
  State.Reset(Off);
  State.SetWanted(On, DefaultFogDelay);
  State.Update(0.25);
  Check(SameValue(State.Current.Density, 0.03, 0.0001), 'fog halfway after half the delay');
  for I := 1 to 10 do
    State.Update(0.1);
  Check(State.Current.SameAs(On), 'fog reaches the wanted one');
  State.SetWanted(Off, 0);
  Check(State.Current.SameAs(Off), 'instantaneous fog changes at once');
  { BLEND: 0 at the side the movedir comes from, 1 at the far side }
  Check(SameValue(FogBlendFactor(Vector3(-100, 0, 0), Vector3(-100, -50, -50), Vector3(100, 50, 50), Vector3(1, 0, 0)), 0) and
    SameValue(FogBlendFactor(Vector3(50, 0, 0), Vector3(-100, -50, -50), Vector3(100, 50, 50), Vector3(1, 0, 0)), 0.75) and
    SameValue(FogBlendFactor(Vector3(50, 0, 0), Vector3(-100, -50, -50), Vector3(100, 50, 50), Vector3(-1, 0, 0)), 0.25),
    'trigger_fog blend factor by position');
  Check(FogFromValues(FogToValues(On), Back) and Back.SameAs(On), 'fog saved as numbers and back');
end;

procedure TestTouch;
var
  V: TVector2;
begin
  V := TouchStickVector(Vector2(100, 100), Vector2(100, 150), 100);
  Check(SameValue(V.Y, 0.5, 1e-5) and SameValue(V.X, 0, 1e-5), 'touch stick: half way up is half forward');
  V := TouchStickVector(Vector2(100, 100), Vector2(400, 100), 100);
  Check(SameValue(V.X, 1, 1e-5), 'touch stick: dragged past the radius is full speed');
  V := TouchStickVector(Vector2(100, 100), Vector2(300, 300), 100);
  Check(SameValue(V.Length, 1, 1e-5) and SameValue(V.X, V.Y, 1e-5), 'touch stick: diagonal keeps its direction, length 1');
end;

function DemoIn(const T, Yaw, Fwd: Single; const Buttons: Integer): TDemoInput;
begin
  Result := Default(TDemoInput);
  Result.Time := T;
  Result.Yaw := Yaw;
  Result.Forward := Fwd;
  Result.Buttons := Buttons;
  Result.HasOrigin := True;
  Result.Origin := Vector3(T * 100, 0, 24);
end;

procedure TestRecord;
var
  R: TQuakeRecorder;
  I: TDemoInput;
begin
  CheckEquals(10, Round(AngleDiff(175, -175)), 'angle difference wraps around');
  Check(ParseDemoInput('1.50 90.0 -10.0 1.00 -0.50 3 10.25 -20.00 24.03', I), 'IN parses');
  Check(SameValue(I.Time, 1.5) and SameValue(I.Pitch, -10) and SameValue(I.Side, -0.5) and
    (I.Buttons = 3) and I.HasOrigin and SameValue(I.Origin.Z, 24.03, 1e-4), 'IN fields');
  Check(ParseDemoInput('2 0 0 0 0 0', I) and not I.HasOrigin, 'IN without a position');
  Check(not ParseDemoInput('2 0 0', I), 'short IN is rejected');
  I := DemoIn(1.5, 90, 1, InButtonFire);
  I.Pitch := -10;
  Check(ParseDemoInput(Copy(FormatDemoInput(I), 4, MaxInt), I) and SameValue(I.Yaw, 90) and
    SameValue(I.Origin.X, 150, 1e-3), 'IN round trip');

  R := TQuakeRecorder.Create('demo1');
  try
    R.Sample(DemoIn(0, 0, 0, 0));
    R.Sample(DemoIn(0.02, 0.1, 0, 0)); { tiny turn: nothing }
    R.Sample(DemoIn(0.04, 0.1, 1, 0)); { forward pressed: right away }
    R.Sample(DemoIn(0.3, 0.1, 1, 0)); { held, moving < KeyInterval: nothing }
    R.Sample(DemoIn(0.6, 0.1, 1, 0)); { position keyframe }
    R.Sample(DemoIn(0.62, 30, 1, 0)); { turn, but within ViewInterval }
    R.Sample(DemoIn(0.66, 30, 1, 0)); { turn }
    R.Sample(DemoIn(1.0, 30, 1, InButtonJump));
    R.Sample(DemoIn(1.02, 30, 1, 0)); { jump kept 0.1 s }
    R.Sample(DemoIn(1.1, 30, 1, 0));
    R.AddTimedCommand(1.2, 'C:3');
    R.Finish(1.5);
    CheckEquals(10, R.Lines.Count, 'recorded lines');
    Check(Copy(R.Lines[1], 1, 8) = 'IN:0.04 ', 'input change recorded at once');
    Check(Copy(R.Lines[2], 1, 8) = 'IN:0.60 ', 'position keyframe while moving');
    Check(Copy(R.Lines[3], 1, 8) = 'IN:0.66 ', 'view change after the view interval');
    Check(ParseDemoInput(Copy(R.Lines[5], 4, MaxInt), I) and SameValue(I.Time, 1.1, 1e-4) and (I.Buttons = 0),
      'jump released after 0.1 s');
    Check(ParseDemoInput(Copy(R.Lines[6], 4, MaxInt), I) and SameValue(I.Time, 1.2, 1e-4) and not I.HasOrigin and
      SameValue(I.Forward, 1), 'timed command waits, holding the inputs, without a stale position');
    Check(R.Lines[7] = 'C:3', 'timed command');
    Check(ParseDemoInput(Copy(R.Lines[8], 4, MaxInt), I) and SameValue(I.Forward, 0) and SameValue(I.Time, 1.5),
      'finish releases the inputs');
    Check(R.Lines[9] = 'V', 'finish logs the state');
  finally
    R.Free;
  end;
end;

procedure TestGamepad;
var
  V: TVector2;
  F, S, Yaw, Pitch, Yaw2, Pitch2: Single;
  E: TInputPressRelease;
  B: TGameControllerButton;
begin
  { Deadzone: small drift ignored, output starts at 0 and reaches 1 }
  Check(ApplyDeadZone(Vector2(0.15, 0.1)).IsZero, 'stick drift inside the deadzone ignored');
  V := ApplyDeadZone(Vector2(0, 0.21));
  Check((V.Y > 0) and (V.Y < 0.05), 'stick just past the deadzone gives a small value');
  Check(SameValue(ApplyDeadZone(Vector2(0, 1)).Y, 1, 1e-5) and
    SameValue(ApplyDeadZone(Vector2(1.2, 0)).X, 1, 1e-5), 'full stick is 1 (clamped)');
  StickToMove(Vector2(0, 1), F, S);
  Check((F > 0.99) and (Abs(S) < 1e-5), 'left stick up moves forward');
  StickToMove(Vector2(-1, 0), F, S);
  Check(S < -0.99, 'left stick left strafes left');
  { Look: right turns right (negative yaw), up looks up, half deflection is
    a quarter speed, sensitivity and invert apply }
  StickToLook(Vector2(1, 0), 1, 1, False, Yaw, Pitch);
  Check(SameValue(Yaw, -GamepadYawSpeed, 0.01) and (Pitch = 0), 'right stick right turns right at full speed');
  StickToLook(Vector2(0, 0.6), 0.5, 1, False, Yaw, Pitch);
  StickToLook(Vector2(0, 0.6), 0.5, 2, True, Yaw2, Pitch2);
  Check((Pitch > 0) and SameValue(Pitch, 0.5 * 0.25 * GamepadPitchSpeed, 0.01), 'look response is squared');
  Check(SameValue(Pitch2, -2 * Pitch, 0.01), 'sensitivity and invert apply to the stick');
  { Menus }
  CheckEquals(Ord(keyArrowDown), Ord(StickToArrow(Vector2(0.2, -0.9))), 'stick down is the down arrow');
  CheckEquals(Ord(keyNone), Ord(StickToArrow(Vector2(0.3, 0.3))), 'centered stick is no arrow');
  CheckEquals(Ord(keyEnter), Ord(GamepadMenuKey(gbSouth)), 'A confirms in menus');
  CheckEquals(Ord(keyEscape), Ord(GamepadMenuKey(gbEast)), 'B goes back in menus');
  E := Default(TInputPressRelease);
  E.EventType := itGameController;
  E.Controller.Button := gbDPadUp;
  Check(GamepadMenuEvent(E).IsKey(keyArrowUp), 'D-pad up is the up arrow in menus');
  CheckEquals(1, GamepadWeaponCycle(gbRightBumper), 'right bumper selects the next weapon');
  CheckEquals(-1, GamepadWeaponCycle(gbLeftBumper), 'left bumper selects the previous weapon');
  { Rebound buttons (the D-pad up / down stay weapon cycling) }
  Settings.BindPadButton(paNextWeapon, gbNorth);
  CheckEquals(1, GamepadWeaponCycle(gbNorth), 'a rebound button cycles weapons');
  CheckEquals(0, GamepadWeaponCycle(gbRightBumper), 'the old button no longer does');
  CheckEquals(1, GamepadWeaponCycle(gbDPadUp), 'D-pad up always selects the next weapon');
  Check(GamepadButtonFromName('Share', B) and (B = gbShare) and not GamepadButtonFromName('trigger', B),
    'gamepad button names');
  Settings.BindPadButton(paJump, gbLeftBumper);
  VirtualGamepad.Held := [gbLeftBumper];
  Check(ReadGamepads(0.01, 1, False).Jump, 'holding the button bound to jump jumps');
  VirtualGamepad.Held := [gbSouth];
  Check(not ReadGamepads(0.01, 1, False).Jump, 'the old jump button (now previous weapon) does not');
  VirtualGamepad.Held := [gbLeftStickClick];
  Check(ReadGamepads(0.01, 1, False).Crouch, 'an unbound left stick click crouches');
  Settings.BindPadButton(paUse, gbLeftStickClick);
  Check(not ReadGamepads(0.01, 1, False).Crouch, 'but not once it is bound to use');
  VirtualGamepad.Held := [];
  Settings.ResetPadButtons;
  CheckEquals(1, GamepadWeaponCycle(gbRightBumper), 'reset restores the right bumper');
end;

procedure TestPlayerTrail;
var
  Trail: TQuakePlayerTrail;
  I: Integer;
  Pos: TVector3;
  T: Single;
begin
  Trail := TQuakePlayerTrail.Create;
  try
    for I := 1 to 10 do
    begin
      Trail.Now := I;
      Trail.Add(Vector3(I, 0, 0));
    end;
    CheckEquals(TQuakePlayerTrail.Length, Trail.Count, 'trail keeps the last 8 spots');
    Check(Trail.FirstAfter(0, Pos, T) and (T = 3) and (Pos.X = 3), 'oldest spot first');
    Check(Trail.FirstAfter(5, Pos, T) and (T = 6), 'next spot after a time');
    Check(not Trail.FirstAfter(10, Pos, T), 'no spot after the newest');
    Check(Trail.LastSpot.X = 10, 'last spot is the newest');
  finally
    Trail.Free;
  end;
end;

const
  PakPath = '../data/paks/quake2_demo.pak';
{ Bytes of an IBSP map rewritten as a QBSP map (the same data in the
  extended layout), like ericw-tools' -qbism output }
function IbspToQbsp(const Data: PByte; const Size: Cardinal): TMemoryStream;
var
  Hdr, Out: TBSPHeader;
  L, I, Count: Integer;
  Lumps: array[0..LUMP_COUNT - 1] of TBytes;
  IN_: ^TIBSPNode; QN: TQBSPNode;
  IL: ^TIBSPLeaf; QL: TQBSPLeaf;
  IF_: ^TIBSPFace; QF: TQBSPFace;
  IE: ^TIBSPEdge; QE: TQBSPEdge;
  ISd: ^TIBSPBrushSide; QS: TQBSPBrushSide;
  W: PWord; LW: LongWord;
  J: Integer;

  procedure Put(const Lump: Integer; const Rec; const RecSize, Index: Integer);
  begin
    Move(Rec, Lumps[Lump][Index * RecSize], RecSize);
  end;

begin
  Move(Data^, Hdr, SizeOf(Hdr));
  for L := 0 to LUMP_COUNT - 1 do
  begin
    SetLength(Lumps[L], Hdr.Lumps[L].Length);
    if Hdr.Lumps[L].Length > 0 then
      Move((Data + Hdr.Lumps[L].Offset)^, Lumps[L][0], Hdr.Lumps[L].Length);
  end;
  Count := Hdr.Lumps[LUMP_NODES].Length div SizeOf(TIBSPNode);
  IN_ := Pointer(Data + Hdr.Lumps[LUMP_NODES].Offset);
  SetLength(Lumps[LUMP_NODES], Count * SizeOf(TQBSPNode));
  for I := 0 to Count - 1 do
  begin
    QN.PlaneNum := IN_[I].PlaneNum;
    QN.Children := IN_[I].Children;
    for J := 0 to 2 do
    begin
      QN.Mins[J] := IN_[I].Mins[J];
      QN.Maxs[J] := IN_[I].Maxs[J];
    end;
    QN.FirstFace := IN_[I].FirstFace;
    QN.NumFaces := IN_[I].NumFaces;
    Put(LUMP_NODES, QN, SizeOf(QN), I);
  end;
  Count := Hdr.Lumps[LUMP_LEAFS].Length div SizeOf(TIBSPLeaf);
  IL := Pointer(Data + Hdr.Lumps[LUMP_LEAFS].Offset);
  SetLength(Lumps[LUMP_LEAFS], Count * SizeOf(TQBSPLeaf));
  for I := 0 to Count - 1 do
  begin
    QL.Contents := IL[I].Contents;
    QL.Cluster := IL[I].Cluster;
    QL.Area := IL[I].Area;
    for J := 0 to 2 do
    begin
      QL.Mins[J] := IL[I].Mins[J];
      QL.Maxs[J] := IL[I].Maxs[J];
    end;
    QL.FirstLeafFace := IL[I].FirstLeafFace;
    QL.NumLeafFaces := IL[I].NumLeafFaces;
    QL.FirstLeafBrush := IL[I].FirstLeafBrush;
    QL.NumLeafBrushes := IL[I].NumLeafBrushes;
    Put(LUMP_LEAFS, QL, SizeOf(QL), I);
  end;
  Count := Hdr.Lumps[LUMP_FACES].Length div SizeOf(TIBSPFace);
  IF_ := Pointer(Data + Hdr.Lumps[LUMP_FACES].Offset);
  SetLength(Lumps[LUMP_FACES], Count * SizeOf(TQBSPFace));
  for I := 0 to Count - 1 do
  begin
    QF.PlaneId := IF_[I].PlaneId;
    QF.Side := IF_[I].Side;
    QF.FirstEdge := IF_[I].FirstEdge;
    QF.NumEdges := IF_[I].NumEdges;
    QF.TexInfoId := IF_[I].TexInfoId;
    QF.Styles := IF_[I].Styles;
    QF.LightmapOffset := IF_[I].LightmapOffset;
    Put(LUMP_FACES, QF, SizeOf(QF), I);
  end;
  Count := Hdr.Lumps[LUMP_EDGES].Length div SizeOf(TIBSPEdge);
  IE := Pointer(Data + Hdr.Lumps[LUMP_EDGES].Offset);
  SetLength(Lumps[LUMP_EDGES], Count * SizeOf(TQBSPEdge));
  for I := 0 to Count - 1 do
  begin
    QE.V0 := IE[I].V0;
    QE.V1 := IE[I].V1;
    Put(LUMP_EDGES, QE, SizeOf(QE), I);
  end;
  Count := Hdr.Lumps[LUMP_BRUSHSIDES].Length div SizeOf(TIBSPBrushSide);
  ISd := Pointer(Data + Hdr.Lumps[LUMP_BRUSHSIDES].Offset);
  SetLength(Lumps[LUMP_BRUSHSIDES], Count * SizeOf(TQBSPBrushSide));
  for I := 0 to Count - 1 do
  begin
    QS.PlaneNum := ISd[I].PlaneNum;
    QS.TexInfo := ISd[I].TexInfo;
    Put(LUMP_BRUSHSIDES, QS, SizeOf(QS), I);
  end;
  for L in [LUMP_LEAFFACES, LUMP_LEAFBRUSHES] do
  begin
    Count := Hdr.Lumps[L].Length div SizeOf(Word);
    W := Pointer(Data + Hdr.Lumps[L].Offset);
    SetLength(Lumps[L], Count * SizeOf(LongWord));
    for I := 0 to Count - 1 do
    begin
      LW := W[I];
      Put(L, LW, SizeOf(LW), I);
    end;
  end;
  Result := TMemoryStream.Create;
  Out := Hdr;
  Out.Ident := QBSP_IDENT;
  Result.WriteBuffer(Out, SizeOf(Out));
  for L := 0 to LUMP_COUNT - 1 do
  begin
    while Result.Position mod 4 <> 0 do
      Result.WriteByte(0);
    Out.Lumps[L].Offset := Result.Position;
    Out.Lumps[L].Length := Length(Lumps[L]);
    if Length(Lumps[L]) > 0 then
      Result.WriteBuffer(Lumps[L][0], Length(Lumps[L]));
  end;
  Result.Position := 0;
  Result.WriteBuffer(Out, SizeOf(Out));
  Result.Position := 0;
end;

procedure TestBenchmark;
var
  B: TQuakeBenchmark;
  R: TBenchmarkResult;
  I: Integer;
begin
  Check(Percentile([], 50) = 0, 'percentile of nothing is 0');
  Check(Percentile([5, 1, 3, 2, 4], 50) = 3, 'median of 1..5 is 3');
  Check(Percentile([5, 1, 3, 2, 4], 100) = 5, 'the 100th percentile is the maximum');
  B := TQuakeBenchmark.Create;
  try
    B.AddFrame(1, 1, 1);
    Check(B.Stop.Frames = 0, 'frames before BS are not counted');
    B.Start;
    { 99 frames of 10 ms and one of 100 ms }
    for I := 1 to 99 do
      B.AddFrame(0.010, 0.002, 30);
    B.AddFrame(0.100, 0.002, 50);
    R := B.Stop;
    Check(R.Frames = 100, 'benchmark counts the frames');
    Check(SameValue(R.P50, 10, 0.001) and SameValue(R.P99, 10, 0.001) and SameValue(R.MaxMs, 100, 0.001),
      'benchmark percentiles: one slow frame is the max, not the 99th percentile of 100');
    Check(SameValue(R.MeanMs, 10.9, 0.001) and SameValue(R.LogicMs, 2, 0.001) and SameValue(R.Shapes, 30.2, 0.001),
      'benchmark means');
    Check(Pos('Benchmark: 100 frames', BenchmarkText(R)) = 1, 'benchmark log line');
  finally
    B.Free;
  end;
  Check((Pos(',BS,', BenchmarkScript) > 0) and (Pos(',BE,S,Q', BenchmarkScript) > 0) and
    (Pos('I:21,', BenchmarkScript) > 0), 'benchmark script tours items 0..21 between BS and BE');
end;

{ Particles are moved by a vertex shader from their spawn data (PositionAt);
  it must stay where the old per-frame integration put them }
procedure TestParticleMotion;
var
  P: TQuakeParticle;
  Pos, Vel: TVector3;
  I: Integer;
begin
  P := TQuakeParticle.Create(nil, Vector3(10, 20, 30), Vector3(100, 150, -50), pkSparks,
    0.5, 1.5, 0.5, Vector3(1, 1, 1));
  try
    Check(TVector3.PerfectlyEquals(P.PositionAt(0), P.Position), 'a particle is drawn at its spawn point first');
    { 30 frames of 1/60 s, integrated like the old RebuildBatch's Update }
    Pos := P.Position;
    Vel := P.Velocity;
    for I := 1 to 30 do
    begin
      Vel.Y := Vel.Y - P.Gravity / 60;
      Pos := Pos + Vel / 60;
    end;
    Check(PointsDistance(Pos, P.PositionAt(0.5)) < 2,
      'the shader''s particle motion matches frame-by-frame integration within 2 units');
    Check(P.PositionAt(0.5).Y < P.Position.Y + 150 * 0.5, 'sparks fall');
    Check(P.Update(0.4) and not P.Update(0.2), 'a particle expires after its life');
  finally
    P.Free;
  end;
end;

procedure TestTick;
var
  C: TQuakeTickClock;
  N, I: Integer;
  Logical, Prev, Cur, D: TTickPose;
begin
  C := TQuakeTickClock.Create;
  try
    { 60 frames of 1/60 s: 40 ticks, whatever the frame rate }
    N := 0;
    for I := 1 to 60 do
      N := N + C.AddFrame(1 / 60);
    Check(N = TicksPerSecond, Format('a second of 60 Hz frames runs %d ticks', [TicksPerSecond]));
    N := 0;
    for I := 1 to 144 do
      N := N + C.AddFrame(1 / 144);
    Check(N = TicksPerSecond, 'a second of 144 Hz frames runs the same ticks');
    Check(C.AddFrame(5) = MaxTicksPerFrame, 'a long stall runs at most MaxTicksPerFrame ticks');
    Check(C.AddFrame(0) = 0, 'and the rest of it is dropped');
    Check(C.AddFrame(TickSeconds / 2) = 0, 'half a tick runs none');
    Check(SameValue(C.Alpha, 0.5, 0.01), 'alpha is the part of a tick left over');
  finally
    C.Free;
  end;

  Prev.Translation := Vector3(0, 0, 0);
  Prev.Rotation := Vector4(0, 1, 0, 0);
  Cur.Translation := Vector3(10, 0, 0);
  Cur.Rotation := Vector4(0, 1, 0, 1);
  Logical := Cur;
  D := TickDrawnPose(Logical, Prev, Cur, 0.25);
  Check(TVector3.Equals(D.Translation, Vector3(2.5, 0, 0), 0.001), 'drawn a quarter of the way after the previous tick');
  Check(SameValue(D.Rotation.W, 0.25, 0.001), 'turned a quarter of the way');
  D := TickDrawnPose(Logical, Prev, Cur, 1);
  Check(TVector3.Equals(D.Translation, Cur.Translation, 0.001), 'drawn at the last tick at alpha 1');
  { Pushed by a lift after the tick: the push is kept }
  Logical.Translation := Vector3(10, 5, 0);
  D := TickDrawnPose(Logical, Prev, Cur, 0.5);
  Check(TVector3.Equals(D.Translation, Vector3(5, 5, 0), 0.001), 'a push after the tick is kept');
  { A teleport is not drawn halfway }
  Cur.Translation := Vector3(500, 0, 0);
  Logical := Cur;
  D := TickDrawnPose(Logical, Prev, Cur, 0.5);
  Check(TVector3.Equals(D.Translation, Cur.Translation, 0.001), 'a jump is drawn where it landed');
end;

procedure TestDeathmatch;
var
  Def: PQuakeItemDef;

  function Allowed(const AClass: String; const Flags: Integer): Boolean;
  begin
    Def := FindItemDef(AClass);
    Result := (Def <> nil) and ItemAllowedByDMFlags(Def^, Flags);
  end;

  function Respawn(const AClass: String): Single;
  begin
    Def := FindItemDef(AClass);
    if Def = nil then
      Exit(-1);
    Result := ItemRespawnSeconds(Def^);
  end;

begin
  { SetRespawn times }
  Check(Respawn('weapon_railgun') = 30, 'deathmatch: weapons come back after 30 s');
  Check(Respawn('ammo_slugs') = 30, 'deathmatch: ammo after 30 s');
  Check(Respawn('item_health') = 30, 'deathmatch: health after 30 s');
  Check(Respawn('item_health_mega') = 20, 'deathmatch: the megahealth after 20 s');
  Check(Respawn('item_armor_body') = 20, 'deathmatch: armor after 20 s');
  Check(Respawn('item_quad') = 60, 'deathmatch: the quad after 60 s');
  Check(Respawn('item_invulnerability') = 300, 'deathmatch: the invulnerability after 300 s');
  Check(Respawn('item_pack') = 180, 'deathmatch: the pack after 180 s');
  Check(Respawn('key_blue_key') = 0, 'deathmatch: keys never come back');
  { dmflags removing items (SpawnItem) }
  Check(Allowed('item_armor_body', 0) and not Allowed('item_armor_body', DF_NO_ARMOR) and
    not Allowed('item_power_shield', DF_NO_ARMOR), 'dmflags: no armor removes armor and power armor');
  Check(not Allowed('item_quad', DF_NO_ITEMS) and Allowed('item_power_screen', DF_NO_ITEMS) and
    Allowed('item_bandolier', DF_NO_ITEMS) and Allowed('weapon_railgun', DF_NO_ITEMS),
    'dmflags: no items removes powerups only');
  Check(not Allowed('item_health_large', DF_NO_HEALTH) and not Allowed('item_adrenaline', DF_NO_HEALTH) and
    not Allowed('item_ancient_head', DF_NO_HEALTH) and Allowed('item_quad', DF_NO_HEALTH),
    'dmflags: no health removes health, the adrenaline and the ancient head');
  { DMFlag only counts in deathmatch }
  DMFlags := DF_WEAPONS_STAY;
  Deathmatch := False;
  Check(not DMFlag(DF_WEAPONS_STAY), 'dmflags do nothing outside deathmatch');
  Deathmatch := True;
  Check(DMFlag(DF_WEAPONS_STAY) and not DMFlag(DF_NO_FALLING), 'dmflags bits in deathmatch');
  Deathmatch := False;
  DMFlags := 0;
end;

type
  { The host bridge's events, counted }
  TLinkEvents = class
    Connected, Disconnected: Integer;
    Room: Boolean;
    LastPeer: String;
    Channel: TNetLoopback;
    function Connect(const Peer: String; const AChannel: TNetLoopback): TObject;
    procedure Disconnect(const Peer: String; const Ref: TObject);
  end;

function TLinkEvents.Connect(const Peer: String; const AChannel: TNetLoopback): TObject;
begin
  if not Room then
    Exit(nil);
  Inc(Connected);
  LastPeer := Peer;
  Channel := AChannel;
  Result := Self;
end;

procedure TLinkEvents.Disconnect(const Peer: String; const Ref: TObject);
begin
  Inc(Disconnected);
end;

procedure TestNetLink;
var
  HostLink, JoinLink: TNetMemoryLink;
  Host: TNetHostBridge;
  Join: TNetJoinBridge;
  Events: TLinkEvents;
  Msg: TNetMessage;
  Data: TBytes;
  H, Peer: String;
  Port, I: Integer;
  {$ifndef WASI}
  A, B: TNetUdpLink;
  Got: Boolean;
  {$endif}
begin
  Check(SplitHostPort('127.0.0.1:27999', H, Port) and (H = '127.0.0.1') and (Port = 27999) and
    SplitHostPort('localhost', H, Port) and (Port = DefaultNetPort) and not SplitHostPort('a:b', H, Port),
    'net link: host:port addresses');
  SetLength(Data, 256);
  for I := 0 to 255 do
    Data[I] := I;
  H := BytesToHex(Data);
  Check((Length(H) = 512) and (Copy(H, 1, 6) = '000102') and (Copy(H, 507, 6) = 'fdfeff') and
    HexToBytes(H, Data) and (Length(Data) = 256) and (Data[171] = 171) and HexToBytes('A0ff', Data) and
    (Data[0] = $A0) and not HexToBytes('abc', Data) and not HexToBytes('0g', Data),
    'net link: the web link''s hex text, both ways');
  Events := TLinkEvents.Create;
  Msg := TNetMessage.Create;
  HostLink := TNetMemoryLink.Create('host');
  JoinLink := TNetMemoryLink.Create('join');
  HostLink.Connect(JoinLink);
  Host := TNetHostBridge.Create(HostLink);
  Host.OnConnect := @Events.Connect;
  Host.OnDisconnect := @Events.Disconnect;
  Join := TNetJoinBridge.Create(JoinLink, 'host');
  try
    { No room: refused, the joiner hears the goodbye }
    Msg.Clear;
    Msg.WriteByte(7);
    Join.Channel.SendToServer(Msg);
    Join.Pump(0.1);
    Host.Pump(0.1);
    Join.Pump(0.1);
    Check((Events.Connected = 0) and (Host.PeerCount = 0) and (Join.Silence > PeerTimeout),
      'net link: a host without room refuses a peer');
    { With room: the joiner's packet makes it a client; packets both ways }
    Events.Room := True;
    Msg.Clear;
    Msg.WriteByte(ClcMove);
    Msg.WriteLong(1234);
    Join.Channel.SendToServer(Msg);
    Join.Pump(0.1);
    Host.Pump(0.1);
    Check((Events.Connected = 1) and (Host.PeerCount = 1) and (Events.LastPeer = 'join'),
      'net link: a peer that sends becomes a client of the host');
    Check((Events.Channel <> nil) and Events.Channel.ReceiveOnServer(Data) and (Length(Data) = 5) and
      (Data[0] = ClcMove) and not Events.Channel.ReceiveOnServer(Data),
      'net link: the joiner''s message reaches the server end of its channel');
    Msg.Clear;
    Msg.WriteByte(SvcPrint);
    Msg.WriteString('hello');
    Events.Channel.SendToClient(Msg);
    Host.Pump(0.1);
    Join.Pump(0.1);
    Check(Join.Channel.ReceiveOnClient(Data) and (Length(Data) = Msg.Size) and (Data[0] = SvcPrint) and
      (Join.Silence = 0), 'net link: the server''s message reaches the joiner''s client');
    { Silence: the peer is dropped after PeerTimeout }
    for I := 1 to 11 do
      Host.Pump(1);
    Check((Host.PeerCount = 0) and (Events.Disconnected = 1), 'net link: a silent peer times out');
    { It comes back, then says goodbye (the joiner quits) }
    Join.Channel.SendToServer(Msg);
    Join.Pump(0.1);
    Host.Pump(0.1);
    FreeAndNil(Join);
    Host.Pump(0.1);
    Check((Events.Connected = 2) and (Events.Disconnected = 2) and (Host.PeerCount = 0),
      'net link: a joiner that quits leaves at once');
  finally
    Join.Free;
    Host.Free;
    Msg.Free;
    Events.Free;
  end;
  {$ifndef WASI}
  { Real UDP on localhost }
  A := TNetUdpLink.Create(0, '127.0.0.1');
  B := TNetUdpLink.Create(0, '127.0.0.1');
  try
    Check(A.Opened and B.Opened and (A.Port > 0) and (A.Port <> B.Port), 'net link: UDP sockets open on free ports');
    SetLength(Data, 3);
    Data[0] := 1;
    Data[1] := 2;
    Data[2] := 3;
    Got := False;
    if A.Send('localhost:' + IntToStr(B.Port), Data) then
      for I := 1 to 200 do
      begin
        Got := B.Receive(Peer, Data);
        if Got then
          Break;
        Sleep(5);
      end;
    Check(Got and (Length(Data) = 3) and (Data[2] = 3) and (Peer = '127.0.0.1:' + IntToStr(A.Port)) and
      (B.NormalizePeer('localhost:' + IntToStr(A.Port)) = Peer), 'net link: a UDP datagram on localhost, with its sender');
  finally
    A.Free;
    B.Free;
  end;
  {$endif}
end;

procedure TestBots;
var
  Stats: TQuakePlayerStats;

  function Worth(const AClass: String; const WeaponsStay: Boolean = False): Single;
  var
    Def: PQuakeItemDef;
  begin
    Def := FindItemDef(AClass);
    if Def = nil then
      Exit(-1);
    Result := BotItemWorth(Def^, Stats, WeaponsStay);
  end;

begin
  { Angles }
  Check(SameValue(BotAngleDiff(350, 10), -20, 0.001) and SameValue(BotAngleDiff(10, 350), 20, 0.001),
    'bots: angle differences wrap at 360');
  Check(SameValue(BotTurn(350, 20, 10), 0, 0.001) and SameValue(BotTurn(10, 20, 30), 20, 0.001) and
    SameValue(BotTurn(20, 350, 10), 10, 0.001), 'bots: turning takes the short way, at most the step');
  Check((BotReactionTime(3) < BotReactionTime(0)) and (BotAimSpread(3) < BotAimSpread(0)) and
    (BotTurnSpeed(3) > BotTurnSpeed(0)) and (BotReactionTime(9) = BotReactionTime(3)),
    'bots: better skill reacts sooner, aims closer, turns faster (skill 0..3)');
  { Weapons: the best owned one with ammo, no splash close by }
  Stats := Default(TQuakePlayerStats);
  Stats.WeaponMask := (1 shl 1) or (1 shl 7) or (1 shl 9);
  Stats.Ammo[atRockets] := 5;
  Stats.Ammo[atSlugs] := 5;
  Check((BotWeaponChoice(Stats, 400) = 7) and (BotWeaponChoice(Stats, 100) = 9),
    'bots: rockets at range, the railgun close by');
  Stats.Ammo[atSlugs] := 0;
  Check(BotWeaponChoice(Stats, 100) = 1, 'bots: the blaster when nothing else may fire');
  { A bot playing from snapshots knows items by their models }
  Check((ItemDefOfModel(FindItemDef('weapon_rocketlauncher')^.Model) <> nil) and
    (ItemDefOfModel(FindItemDef('weapon_rocketlauncher')^.Model)^.Category = icWeapon) and
    (ItemDefOfModel(FindItemDef('item_armor_body')^.Model)^.Category = icArmor) and
    (ItemDefOfModel('models/monsters/soldier/tris.md2') = nil) and (ItemDefOfModel('') = nil),
    'bots: items known by the models snapshots show');
  { Items: what it lacks }
  Stats.Health := 100;
  Stats.MaxHealth := 100;
  Stats.MaxAmmo[atShells] := 100;
  Check((Worth('weapon_shotgun') >= 3) and (Worth('weapon_railgun', True) = 0) and
    (Worth('weapon_railgun', False) > 0), 'bots: new weapons are worth most, owned ones nothing when weapons stay');
  Check((Worth('item_health') = 0) and (Worth('item_health_mega') > 0) and (Worth('ammo_shells') > 0) and
    (Worth('key_blue_key') = 0), 'bots: no health at full health, ammo while not full, never keys');
  Stats.Health := 50;
  Check(Worth('item_health') > Worth('ammo_shells'), 'bots: health matters more when hurt');
end;

procedure TestNet;
var
  Msg: TNetMessage;
  A, B: TVector3;
  Cmd0, Cmd1, Cmd2: TNetUserCmd;
  Old, New, Got, SOld, SNew: TNetEntityStates;
  P0, P1, P2: TNetPlayerState;
  Loop: TNetLoopback;
  Data: TBytes;
  Client: TQuakeClient;
  F: TNetFrame;
  Size, I: Integer;
  Input: TPMoveInput;
  PM: TQuakePMove;
  M: TMatrix4;
  Scale: Single;

  function Ent(const Number, Model, Frame: Integer; const X: Single): TNetEntityState;
  begin
    Result := NullEntityState(Number);
    Result.ModelIndex := Model;
    Result.Frame := Frame;
    Result.Origin := Vector3(X, 2, 3);
    Result.Angles := Vector3(0, QuantizeAngle(45), 0);
    Result.OldFrame := Frame;
    Result.Lerp := 128;
    Result.Scale := 1;
  end;

  { Read back what was written (or Bytes) }
  procedure Reread(const Bytes: TBytes);
  begin
    Msg.Free;
    Msg := TNetMessage.CreateFrom(Bytes);
  end;

  procedure SendFrame(const Num, Delta: Integer; const Base, States: TNetEntityStates;
    const BaseP, P: TNetPlayerState; const Header: Boolean);
  begin
    Msg.Clear;
    if Header then
    begin
      Msg.WriteByte(SvcServerData);
      Msg.WriteString('demo1');
      Msg.WriteByte(1);
      Msg.WriteByte(2);
      Msg.WriteByte(SvcConfigString);
      Msg.WriteWord(1);
      Msg.WriteString('models/monsters/soldier/tris.md2');
    end;
    Msg.WriteByte(SvcFrame);
    Msg.WriteLong(Num);
    Msg.WriteLong(Delta);
    Msg.WriteByte(SvcPlayerInfo);
    WriteDeltaPlayerState(Msg, BaseP, P);
    Msg.WriteByte(SvcPacketEntities);
    WritePacketEntities(Msg, Base, States);
    Loop.SendToClient(Msg);
  end;

begin
  Msg := TNetMessage.Create;
  try
    { Message fields read back as written }
    Msg.WriteByte(200);
    Msg.WriteShort(-1234);
    Msg.WriteWord(65000);
    Msg.WriteLong(-123456789);
    Msg.WriteFloat(3.25);
    Msg.WriteString('weapon 7');
    Msg.WriteVector(Vector3(1.5, -2, 1e6));
    Msg.WriteAngle16(90);
    Reread(Msg.ToBytes);
    Check(Msg.ReadByte = 200, 'Net: byte');
    Check(Msg.ReadShort = -1234, 'Net: short');
    Check(Msg.ReadWord = 65000, 'Net: word');
    Check(Msg.ReadLong = -123456789, 'Net: long');
    Check(Msg.ReadFloat = 3.25, 'Net: float');
    Check(Msg.ReadString = 'weapon 7', 'Net: string');
    Check(TVector3.PerfectlyEquals(Msg.ReadVector, Vector3(1.5, -2, 1e6)), 'Net: vector');
    Check(Msg.ReadAngle16 = 90, 'Net: angle');
    Check(Msg.AtEnd and not Msg.BadRead, 'Net: message read to its end');
    Check((Msg.ReadLong = 0) and Msg.BadRead, 'Net: a read past the end gives 0 and BadRead');
  finally
    Msg.Free;
  end;

  { Angles: 16 bits, -180 .. 180 }
  Check(QuantizeAngle(180) = -180, 'Net: angle 180 reads as -180');
  Check(AngleToShort(QuantizeAngle(37.3)) = AngleToShort(37.3), 'Net: a quantized angle codes the same');
  A := RotationToQuakeAngles(Vector4(0, 1, 0, DegToRad(90)));
  Check(TVector3.Equals(A, Vector3(0, 90, 0), 0.01), 'Net: yaw 90 of a monster rotation: ' + A.ToString);
  A := Vector3(20, -135, 30);
  B := RotationToQuakeAngles(QuakeAnglesToRotation(A));
  Check(TVector3.Equals(A, B, 0.01), 'Net: pitch / yaw / roll round trip: ' + B.ToString);
  Check(TVector3.Equals(NetAnglesToDir(0, 90), YawToCgeDir(90), 1e-5), 'Net: usercmd yaw 90 is YawToCgeDir(90)');
  { A model scene's world matrix: rotated, scaled by 2 (MODEL_SCALE) }
  M := TranslationMatrix(Vector3(1, 2, 3)) * RotationMatrixRad(QuakeAnglesToRotation(Vector3(10, 120, 180)).W,
    QuakeAnglesToRotation(Vector3(10, 120, 180)).XYZ) * ScalingMatrix(Vector3(2, 2, 2));
  A := MatrixToQuakeAngles(M, Scale);
  Check(SameValue(Scale, 2, 1e-4) and SameValue(A.X, 10, 0.01) and SameValue(A.Y, 120, 0.01) and
    SameValue(Abs(A.Z), 180, 0.01), 'Net: angles and scale of a matrix: ' + A.ToString);
  Check(SameValue(LerpAngle(170, -170, 0.5), 180, 1e-3), 'Net: angles blend the short way round');
  Check(NetAnglesToDir(30, 0).Y < -0.49, 'Net: pitch down positive');

  { usercmd: only what changed }
  Input := Default(TPMoveInput);
  Input.Forward := 1;
  Input.Side := -0.5;
  Input.Jump := True;
  Input.Dir := Vector3(0, 1, 0);
  Input.Dt := 0.016;
  Cmd1 := PMoveInputToUserCmd(Input, 16);
  Cmd1.Buttons := NetButtonAttack;
  Check(Cmd1.Angles[1] = AngleToShort(90), 'Net: usercmd yaw of Quake +Y is 90');
  Check(TVector3.Equals(UserCmdToPMoveInput(Cmd1).Dir, Vector3(0, 1, 0), 1e-4) and
    SameValue(UserCmdToPMoveInput(Cmd1).Dt, 0.016, 1e-6) and UserCmdToPMoveInput(Cmd1).Jump,
    'Net: usercmd back to pmove input');
  Check((Cmd1.ForwardMove = NetMoveScale) and (Cmd1.SideMove = -NetMoveScale div 2) and
    (Cmd1.UpMove = NetMoveScale) and (Cmd1.Buttons = NetButtonAttack) and (Cmd1.Msec = 16),
    'Net: usercmd moves, jump, attack, msec');
  Msg := TNetMessage.Create;
  try
    Cmd0 := Default(TNetUserCmd);
    WriteDeltaUserCmd(Msg, Cmd0, Cmd1);
    WriteDeltaUserCmd(Msg, Cmd1, Cmd1);
    Size := Msg.Size;
    Reread(Msg.ToBytes);
    Cmd2 := ReadDeltaUserCmd(Msg, Cmd0);
    Check(CompareMem(@Cmd1, @Cmd2, SizeOf(Cmd1)), 'Net: usercmd delta round trip');
    Cmd2 := ReadDeltaUserCmd(Msg, Cmd2);
    Check(CompareMem(@Cmd1, @Cmd2, SizeOf(Cmd1)) and Msg.AtEnd, 'Net: unchanged usercmd');
    Check(Size < 40, Format('Net: two usercmds in %d bytes', [Size]));
  finally
    Msg.Free;
  end;

  { Packet entities: changed, new, unchanged and removed ones }
  Old := [Ent(2, 1, 0, 100), Ent(3, 1, 5, 200), Ent(5, 2, 0, 300)];
  New := [Ent(2, 1, 1, 104), Ent(4, 3, 0, 50), Ent(5, 2, 0, 300)];
  New[0].OldFrame := 0;
  New[0].Lerp := 200;
  New[0].Scale := 2;
  Msg := TNetMessage.Create;
  try
    WritePacketEntities(Msg, Old, New);
    Size := Msg.Size;
    Reread(Msg.ToBytes);
    Check(ReadPacketEntities(Msg, Old, Got), 'Net: packet entities read');
    Check((Length(Got) = 3) and EntityStatesEqual(Got[0], New[0]) and EntityStatesEqual(Got[1], New[1]) and
      EntityStatesEqual(Got[2], New[2]), 'Net: packet entities match after the delta');
    Check(Size < 60, Format('Net: delta of 3 entities in %d bytes', [Size]));
    Msg.Clear;
    WritePacketEntities(Msg, New, New);
    CheckEquals(2, Msg.Size, 'Net: nothing changed: only the end marker');
    Msg.Clear;
    WritePacketEntities(Msg, New, nil);
    Reread(Msg.ToBytes);
    Check(ReadPacketEntities(Msg, New, Got) and (Length(Got) = 0), 'Net: all removed');

    { Solid boxes (players, barrels) go past the 16 bits: the number's top
      bit says another byte of bits follows }
    SOld := [Ent(2, 1, 0, 100)];
    SNew := [Ent(2, 1, 0, 100), Ent(700, 3, 0, 50)];
    SNew[0].SolidMins := Vector3(-16, -16, -24);
    SNew[0].SolidMaxs := Vector3(16, 16, 32);
    SNew[1].SolidMins := Vector3(-12.5, -10, 0);
    SNew[1].SolidMaxs := Vector3(11, 10.25, 40);
    Msg.Clear;
    WritePacketEntities(Msg, SOld, SNew);
    Reread(Msg.ToBytes);
    Check(ReadPacketEntities(Msg, SOld, Got) and (Length(Got) = 2) and EntityStatesEqual(Got[0], SNew[0]) and
      EntityStatesEqual(Got[1], SNew[1]) and (Got[1].Number = 700), 'Net: solid boxes after the delta');
    Msg.Clear;
    WritePacketEntities(Msg, SNew, SNew);
    CheckEquals(2, Msg.Size, 'Net: an unchanged solid box is not sent again');

    { Player state: stats by bit }
    P0 := Default(TNetPlayerState);
    P1 := P0;
    P1.Origin := Vector3(1, 2, 3);
    P1.ViewAngles := Vector3(QuantizeAngle(-10), QuantizeAngle(270), 0);
    P1.GunIndex := 3;
    P1.Stats[StatHealth] := 100;
    P1.Stats[StatAmmo] := -1;
    Msg.Clear;
    WriteDeltaPlayerState(Msg, P0, P1);
    WriteDeltaPlayerState(Msg, P1, P1);
    Reread(Msg.ToBytes);
    P2 := ReadDeltaPlayerState(Msg, P0);
    Check(PlayerStatesEqual(P1, P2), 'Net: player state round trip');
    P2 := ReadDeltaPlayerState(Msg, P2);
    Check(PlayerStatesEqual(P1, P2) and Msg.AtEnd, 'Net: unchanged player state');
  finally
    Msg.Free;
  end;

  { Loopback and the client: a full snapshot, a delta, a delta from a
    snapshot the client doesn't have }
  Loop := TNetLoopback.Create;
  Client := TQuakeClient.Create(Loop);
  Msg := TNetMessage.Create;
  try
    SendFrame(1, -1, nil, Old, P0, P1, True);
    SendFrame(2, 1, Old, New, P1, P1, False);
    CheckEquals(2, Loop.PacketsToClient, 'Net: loopback packets');
    Client.ReadPackets;
    F := Client.Frame;
    Check(F.Valid and (F.ServerFrame = 2) and (Length(F.Entities) = 3) and
      EntityStatesEqual(F.Entities[1], New[1]) and PlayerStatesEqual(F.Player, P1),
      'Net: client snapshot after a delta');
    Check((Client.MapName = 'demo1') and Client.Deathmatch and (Client.Skill = 2) and
      (Client.ModelNames[1] = 'models/monsters/soldier/tris.md2'),
      'Net: client map and model table');
    { A reliable batch comes in every packet until acknowledged: run once }
    for I := 1 to 2 do
    begin
      Msg.Clear;
      Msg.WriteByte(SvcConfigString);
      Msg.WriteWord(2);
      Msg.WriteString('models/monsters/tank/tris.md2');
      Data := Msg.ToBytes;
      Msg.Clear;
      Msg.WriteByte(SvcReliable);
      Msg.WriteWord(5);
      Msg.WriteWord(Length(Data));
      Msg.WriteBytes(Data);
      Loop.SendToClient(Msg);
    end;
    Client.ReadPackets;
    Check((Client.ModelNames[2] = 'models/monsters/tank/tris.md2') and (Client.ReliableBatches = 1),
      'Net: a resent reliable batch runs once');
    SendFrame(9, 7, New, Old, P1, P1, False);
    Client.ReadPackets;
    CheckEquals(1, Client.BadFrames, 'Net: delta from a missing snapshot refused');
    Check(not Client.Frame.Valid, 'Net: the client then asks for a full snapshot');
    Client.AddCommand('use');
    Client.SendMove(True, Vector3(0, 1, 0));
    Check(Loop.ReceiveOnServer(Data) and (Data[0] = ClcMove), 'Net: client move sent');
    Reread(Data);
    Msg.ReadByte;
    CheckEquals(-1, Msg.ReadLong, 'Net: acknowledges no snapshot');
    CheckEquals(1, Msg.ReadLong, 'Net: command sequence');
    Cmd2 := ReadDeltaUserCmd(Msg, Default(TNetUserCmd));
    Check((Cmd2.Buttons = NetButtonAttack) and (Cmd2.Msec = 0) and (Cmd2.Angles[1] = AngleToShort(90)),
      'Net: a command without a move keeps the view and the buttons');
    Check((Msg.ReadByte = ClcStringCmd) and (Msg.ReadString = 'use') and Msg.AtEnd,
      'Net: string command after the move');
  finally
    Msg.Free;
    Client.Free;
    Loop.Free;
  end;

  { Prediction (noclip: pmove without traces): from the snapshot's state,
    the commands the server hasn't run, then this frame's }
  Loop := TNetLoopback.Create;
  Client := TQuakeClient.Create(Loop);
  PM := TQuakePMove.Create;
  Msg := TNetMessage.Create;
  try
    P1 := Default(TNetPlayerState);
    P1.PmFlags := PmfNoclip;
    SendFrame(1, -1, nil, nil, P0, P1, True);
    Client.ReadPackets;
    Input := Default(TPMoveInput);
    Input.Forward := 1;
    Input.Dir := Vector3(1, 0, 0);
    Input.Dt := 0.0405;
    Client.Predict(Input, PM);
    { 40 ms of 300 * 1.5 units a second; 0.5 ms carried to the next frame }
    Check(SameValue(PM.Origin.X, 18, 0.01), 'Net: predicted move: ' + PM.Origin.ToString);
    Client.SendMove(False, Input.Dir);
    Client.Predict(Input, PM);
    Check(SameValue(PM.Origin.X, 36 + 0.45, 0.01), 'Net: an unacknowledged command replayed: ' + PM.Origin.ToString);
    Client.SendMove(False, Input.Dir);
    CheckEquals(2, Client.CommandsSent, 'Net: commands sent');
    { The server ran command 1 and moved the player 18 units }
    P2 := P1;
    P2.Origin := Vector3(18, 0, 0);
    P2.CommandAck := 1;
    SendFrame(2, 1, nil, nil, P1, P2, False);
    Client.ReadPackets;
    Client.Predict(Input, PM);
    Check(SameValue(PM.Origin.X, 18 + 18.45 + 18, 0.01), 'Net: prediction rebased on the snapshot: ' + PM.Origin.ToString);
    Check((Client.PredictionChecks = 1) and (Client.PredictionErrors = 0),
      Format('Net: prediction checked against the server (%d checks, %d errors)',
        [Client.PredictionChecks, Client.PredictionErrors]));
  finally
    Msg.Free;
    PM.Free;
    Client.Free;
    Loop.Free;
  end;
end;

procedure TestWebParams;
var
  Ignored: TStringList;

  function Joined(const A: TStringArray): String;
  var
    S: String;
  begin
    Result := '';
    for S in A do
      Result := Result + '|' + S;
  end;

begin
  Check(UrlDecodeComponent('W%3A1%2CS+Q') = 'W:1,S Q', 'address components are URL-decoded');
  Check(Joined(QueryToParameters('')) = '', 'no address parameters, no arguments');
  Check(Joined(QueryToParameters('?map=demo2&skill=2&touch=1&fps=1')) = '|+set|skill|2|--touch|--fps|+map|demo2',
    'map, skill, touch and fps from the address');
  Check(Joined(QueryToParameters('touch=0&fps=0')) = '', 'touch=0 / fps=0 add nothing');
  Check(Joined(QueryToParameters('?demo=W:1,S,Q')) = '|--autotest|demo1|web|--demo|W:1,S,Q',
    'a demo script runs as an autotest on demo1');
  Check(Joined(QueryToParameters('?map=demo3&demo=W%3A1%2CQ')) = '|--autotest|demo3|web|--demo|W:1,Q',
    'a demo script on the chosen map, URL-decoded');
  Ignored := TStringList.Create;
  try
    QueryToParameters('?foo=1&map=demo1&bar&scale=0.5&fullres=1', Ignored);
    Check(Ignored.CommaText = 'foo,bar', 'unknown address keys are reported (scale / fullres are the page''s)');
  finally
    Ignored.Free;
  end;
  Check(Joined(QueryToParameters('?map=demo1&deathmatch=1&host=duel')) =
    '|+set|deathmatch|1|+set|port|27910|+set|hostname|duel|+map|demo1',
    'address host=<name>: hosting under that page name');
  Check(Joined(QueryToParameters('?connect=duel&demo=W:1')) = '|+connect|duel|--autotest|demo1|web|--demo|W:1',
    'address connect=<name>: joining that page (a script still runs)');
end;

procedure TestModSupport;
var
  Dir: String;
  Img: TRGBImage;
  Info: TQuakeWalInfo;
  Zipper: TZipper;
  Md2: TMemoryStream;
  Def: PQuakeMonsterDef;
  Data: PByte;
  Size: Cardinal;
  A, B: TQuakeBsp;
  I, Same: Integer;
  P: TVector3;
  Bits: Cardinal;
  KeysOk: Boolean;
begin
  { A mod folder: loose files (a PNG-only texture) and a .pkz with a
    model of a monster this port has no code for (a Quake 1 dog) }
  Dir := GetTempDir + 'castle_quake2_modtest' + PathDelim;
  ForceDirectories(Dir + 'textures' + PathDelim + 'cotvtest');
  Img := TRGBImage.Create(16, 8);
  try
    Img.Clear(Vector4Byte(200, 40, 40, 255));
    SaveImage(Img, FilenameToUriSafe(Dir + 'textures' + PathDelim + 'cotvtest' + PathDelim + 'onlypng.png'));
  finally
    Img.Free;
  end;
  Check(Pak.AddDirectory(Dir) >= 1, 'a mod folder''s loose files are added');
  Check(Palette.LoadWal('cotvtest/onlypng', Info) and (Info.Width = 16) and (Info.Height = 8),
    'a texture with only a PNG (Quake 2 Remastered / mods) loads, at the image''s size');

  Check(FindMonsterDef('monster_dog') = nil, 'no generic monster without its model');
  Md2 := Pak.GetStream('models/monsters/soldier/tris.md2');
  Zipper := TZipper.Create;
  try
    Zipper.FileName := Dir + 'pak9.pkz';
    Zipper.Entries.AddFileEntry(Md2, 'models/monsters/dog/tris.md2');
    Zipper.ZipAllFiles;
  finally
    Zipper.Free;
    Md2.Free;
  end;
  Check(Pak.AddZip(Dir + 'pak9.pkz') and Pak.FileExists('models/monsters/dog/tris.md2') and
    (Pak.GetStream('models/monsters/dog/tris.md2') <> nil), 'a .pkz archive''s files are read');
  Def := FindMonsterDef('monster_dog');
  Check((Def <> nil) and IsGenericMonsterDef(Def) and (Def^.Health = 50) and (Def^.Attack = akMelee) and
    (Def^.Model = 'models/monsters/dog/tris.md2'), 'a Call of the Void monster gets a generic definition (model, health 50, melee)');
  Check(FindMonsterDef('monster_dog') = Def, 'the generic definition is made once');
  Check(FindMonsterDef('monster_ogre') = nil, 'but only when its model is there');

  { Keys: Quake II Remastered's and Call of the Void's too, each its own bit }
  Bits := 0;
  KeysOk := True;
  for I := Low(ItemDefs) to High(ItemDefs) do
    if ItemDefs[I].Category = icKey then
    begin
      if (ItemDefs[I].Amount <= 0) or ((ItemDefs[I].Amount and (ItemDefs[I].Amount - 1)) <> 0) or
         ((Bits and Cardinal(ItemDefs[I].Amount)) <> 0) then
        KeysOk := False;
      Bits := Bits or Cardinal(ItemDefs[I].Amount);
    end;
  Check(KeysOk and (FindItemDef('key_q1_base_gold_key') <> nil) and (FindItemDef('key_green_key') <> nil) and
    (FindItemDef('key_q1_rune_end4')^.Name = 'Rune of Elder Magic'), 'every key (remaster and Call of the Void ones too) has its own bit');

  { QBSP: demo1 rewritten in the extended layout reads the same }
  Data := Pak.GetData('maps/demo1.bsp', Size);
  Pak.AddMemoryFile('maps/qbsptest.bsp', IbspToQbsp(Data, Size));
  A := TQuakeBsp.Create;
  B := TQuakeBsp.Create;
  try
    Check(A.LoadFromPak('maps/demo1.bsp') and B.LoadFromPak('maps/qbsptest.bsp') and B.Extended and not A.Extended,
      'a QBSP (extended) map loads');
    Same := 0;
    for I := 0 to Min(A.FaceCount, B.FaceCount) - 1 do
      if (A.Faces[I].NumEdges = B.Faces[I].NumEdges) and (A.Faces[I].TexInfoId = B.Faces[I].TexInfoId) and
         TVector3.Equals(A.GetFaceVertex(I, 0), B.GetFaceVertex(I, 0)) then
        Inc(Same);
    Check((A.FaceCount = B.FaceCount) and (Same = A.FaceCount) and (A.ClusterCount = B.ClusterCount),
      'its faces, vertices and clusters match the IBSP map');
    Same := 0;
    for I := 0 to 99 do
    begin
      P := Vector3(-1000 + I * 23, -800 + I * 17, -100 + I * 5);
      if A.PointContents(P) = B.PointContents(P) then
        Inc(Same);
    end;
    Check(Same = 100, 'and its tree gives the same contents');
  finally
    A.Free;
    B.Free;
  end;
end;

{ --retail auto / gog / steam: pak0.pak of the first installation found }
function FindRetailPak(const Filter: String): String;
var
  Installs: TQuakeInstallList;
  Root: String;
begin
  Result := '';
  if SameText(Filter, 'auto') then
    Installs := FindQuake2Installs('')
  else
    Installs := FindQuake2Installs(Filter);
  if Length(Installs) = 0 then
  begin
    Writeln('No Quake II installation found (', Filter, ')');
    Halt(2);
  end;
  Root := IncludeTrailingPathDelimiter(Installs[0].Root);
  if FileExists(Root + 'rerelease' + PathDelim + 'baseq2' + PathDelim + 'pak0.pak') then
    Result := Root + 'rerelease' + PathDelim + 'baseq2' + PathDelim + 'pak0.pak'
  else
    Result := Root + 'baseq2' + PathDelim + 'pak0.pak';
  Writeln('Retail data: ', InstallDescription(Installs[0]), ' -> ', Result);
end;

{ misc_insane: animations by spawnflags, sounds, the class report }
procedure TestInsane;
var
  Note: String;
begin
  Check((InsaneAnim('stand,idle,fidget', 0, False) = InsaneStand) and
    (InsaneAnim('walk,run', 0, True) = InsaneWalkInsane) and (InsaneAnim('walk,run', 0, False) = InsaneWalkNormal),
    'insane marine stands and walks (two walks)');
  Check((InsaneAnim('stand,idle,fidget', INSANE_CRAWL, False) = InsaneCrawlStill) and
    (InsaneAnim('walk,run', INSANE_CRAWL, False) = InsaneCrawl) and
    (InsaneAnim('pain', INSANE_CRAWL, False) = InsaneCrawlPain) and
    (InsaneAnim('death,die,dead', INSANE_CRAWL, False) = InsaneCrawlDeath), 'a crawling one crawls');
  Check((InsaneAnim('stand,idle,fidget', INSANE_CRUCIFIED, False) = InsaneCross) and
    (InsaneAnim('pain', INSANE_CRUCIFIED or INSANE_CRAWL, False) = InsaneStruggle) and
    (InsaneAnim('death,die,dead', INSANE_CRUCIFIED, False) = InsaneCrossDead), 'a crucified one hangs and struggles');
  Check((InsanePainSound(100, 1) = 'sound/player/male/pain100_1.wav') and
    (InsanePainSound(60, 2) = 'sound/player/male/pain75_2.wav') and
    (InsanePainSound(10, 1) = 'sound/player/male/pain25_1.wav') and
    (InsaneDeathSound(4) = 'sound/player/male/death4.wav'), 'insane pain / death sounds are the player''s');
  Check((InsaneIdleSound(0.1) = InsaneMoan) and (InsaneIdleSound(0.99) = 'sound/insane/insane10.wav'),
    'insane moans and screams');
  CheckEquals(-50, MonsterGibs('misc_insane').GibHealth, 'insane gib health');
  Check((ClassSupport('misc_insane', Note) = csSupported) and (ClassSupport('monster_commander_body', Note) = csSupported) and
    (ClassSupport('monster_boss3_stand', Note) = csSupported) and (ClassSupport('target_temp_entity', Note) = csSupported) and
    (ClassSupport('func_wall', Note) = csSupported) and (ClassSupport('func_object', Note) = csSupported) and
    (ClassSupport('light_mine2', Note) = csSupported) and (ClassSupport('item_ancient_head', Note) = csSupported),
    'the retail report''s unsupported classes are handled');
  Check(FindItemDef('item_ancient_head')^.Param = POWERUP_ANCIENT_HEAD, 'ancient head item');
  { Hor+: fov 90 is a 4:3 view 73.74 degrees high, 106.26 wide at 16:9 }
  Check((Abs(RadToDeg(HorPlusVerticalFov(90)) - 73.74) < 0.01) and
    (Abs(RadToDeg(2 * ArcTan(Tan(HorPlusVerticalFov(90) / 2) * 16 / 9)) - 106.26) < 0.01),
    'Hor+ field of view like Yamagi Quake II');
end;

{ Finding installations: Steam's library list, what counts as Quake II data }
procedure TestInstalls;
const
  Vdf = '"libraryfolders"'#10'{'#10#9'"0"'#10#9'{'#10#9#9'"path"'#9#9'"C:\\Program Files (x86)\\Steam"'#10 +
    #9#9'"label"'#9#9'""'#10#9#9'"apps"'#10#9#9'{'#10#9#9#9'"2320"'#9#9'"123"'#10#9#9'}'#10#9'}'#10 +
    #9'"1"'#10#9'{'#10#9#9'"path"'#9#9'"/home/me/Steam Games"'#10#9'}'#10'}'#10;
var
  Libs: TStringList;
  Dir: String;
begin
  Libs := ParseSteamLibraryPaths(Vdf);
  try
    Check((Libs.Count = 2) and (Libs[0] = 'C:\Program Files (x86)\Steam') and (Libs[1] = '/home/me/Steam Games'),
      'Steam library paths from libraryfolders.vdf (unescaped, with spaces)');
  finally
    Libs.Free;
  end;
  Dir := IncludeTrailingPathDelimiter(GetTempDir) + 'cq2-installs-test';
  ForceDirectories(Dir + PathDelim + 'rerelease' + PathDelim + 'baseq2');
  try
    Check(not HasQuake2Data(Dir) and not HasQuake2Data(''), 'an empty folder is no Quake II installation');
    TFileStream.Create(Dir + PathDelim + 'rerelease' + PathDelim + 'baseq2' + PathDelim + 'Q2Game.pkz', fmCreate).Free;
    Check(HasQuake2Data(Dir) and HasRemasterData(Dir), 'a rerelease/baseq2 with a .pkz is the remaster');
  finally
    DeleteFile(Dir + PathDelim + 'rerelease' + PathDelim + 'baseq2' + PathDelim + 'Q2Game.pkz');
    RemoveDir(Dir + PathDelim + 'rerelease' + PathDelim + 'baseq2');
    RemoveDir(Dir + PathDelim + 'rerelease');
    RemoveDir(Dir);
  end;
end;

begin
  if (ParamCount >= 2) and (ParamStr(1) = '--generate-designs') then
  begin
    GenerateDesigns(ParamStr(2));
    Exit;
  end;
  if (ParamCount >= 4) and (ParamStr(1) = '--compare') then
  begin
    RunCompare;
    Exit;
  end;
  if not Pak.AddFile(PakPath) then
  begin
    Writeln('Cannot load ', PakPath, ' (run the tests from the tests/ directory)');
    Halt(2);
  end;
  Palette.RegisterProtocol;
  Palette.LoadFromPak;

  if (ParamCount >= 2) and (ParamStr(1) = '--retail') then
  begin
    RetailPak := ParamStr(2);
    if SameText(RetailPak, 'auto') or SameText(RetailPak, 'gog') or SameText(RetailPak, 'steam') then
      RetailPak := FindRetailPak(RetailPak);
    if not Pak.AddFile(RetailPak) then
    begin
      Writeln('Cannot load ', RetailPak);
      Halt(2);
    end;
    TestRetailMonsters;
    { A mod PAK too (Call of the Void): its Quake 1 monsters' models }
    if (ParamCount >= 3) and Pak.AddFile(ParamStr(3)) then
    begin
      { The Reckoning's PAK, Ground Zero's or a Quake 1 mod's }
      if Md2Manager.GetModel('models/monsters/gekk/tris.md2') <> nil then
        TestXatrixModels
      else
      if Md2Manager.GetModel('models/monsters/stalker/tris.md2') <> nil then
      begin
        TestRogueModels;
        TestRogueWeaponModels;
      end else
        TestModQ1Models;
    end;
    Writeln(Format('%d passed, %d failed', [Passed, Failed]));
    if Failed > 0 then
      Halt(1);
    Exit;
  end;

  TestPak;
  TestImages;
  TestBsp;
  TestMd2;
  TestSprite;
  TestCoordinates;
  TestDesigns;
  TestSettings;
  TestSounds;
  TestMapReport;
  TestPlayerTrail;
  TestGamepad;
  TestTouch;
  TestCurrents;
  TestGibs;
  TestClock;
  TestModelLightStyles;
  TestNearestLights;
  TestAutoRenderScale;
  TestParticleDensity;
  TestFog;
  TestWaterView;
  TestTurret;
  TestLevelBsp;
  TestLevelVis;
  TestLevelDoorsWater;
  TestLevelKeysSlime;
  TestLevelLaddersLava;
  TestLevelRamps;
  TestLevelWindows;
  TestLevelDiagonals;
  TestSoundMixer;
  TestLevelLiftsSwitches;
  TestLevelGen;
  TestLevelAmbushes;
  TestLevelNodeFaces;
  TestLevelSecretDoors;
  TestLevelLightStyles;
  TestLevelPassageLights;
  TestMapLevelUrl;
  TestRecord;
  TestGun;
  TestReckoningItems;
  TestRogueItems;
  TestMonsterAttacks;
  TestMonsterMoves;
  TestQ1Monsters;
  TestTrace;
  TestMonsterJump;
  { Last: they add files to the PAKs }
  TestLevelThemes;
  TestModSupport;
  TestBenchmark;
  TestTick;
  TestParticleMotion;
  TestWebParams;
  TestDeathmatch;
  TestBots;
  TestNetLink;
  TestNet;
  TestInstalls;
  TestInsane;

  Writeln(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
    Halt(1);
end.
