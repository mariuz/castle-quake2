{ Deathmatch bots (roadmap E.3). }
unit QuakeBot;

{ A TQuakeBot plays a player like a person at a client would: each frame it
  looks from its player's eye at what a TBotSenses tells it (sight lines
  through its Trace, the enemies and items there are), then decides a usercmd:
  forward / side moves, a jump, the view's yaw and pitch, fire, and weapon
  changes. The view sends that through a test client's loopback channel,
  so the server runs a bot like any other client (pmove, the gun's frames,
  pickups, damage, respawn).

  Enemies: in deathmatch the other living players (not the local one with
  notarget), else live monsters (a helper in single player). Firing waits a
  reaction time after an enemy comes into sight, aims with a spread that
  changes now and then, and turns at a limited speed: all by skill 0..3.
  Without an enemy it goes to the last spot it saw one, else to the best
  item it can see (worth by what it lacks), else wanders, turning away from
  walls, drops and lava / slime; it jumps and turns when stuck.

  Senses (roadmap E.4 step 3): TWorldBotSenses reads the server's world
  (the bots of E.3: test clients of the hosting game); TClientBotSenses
  reads only what a client has: its last snapshot (the other players are
  entities 1 .. MaxNetClients, items rotate and show an item's model), its
  predicted player, the stats the snapshot carries (ammo only of the
  weapon in hand: other ammo is what it saw last, else unknown) and the
  map's brushes for sight lines. The view plays with one (botplay), also
  in a joining game. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Math, CastleVectors,
  QuakeHud, QuakeEntities, QuakeTrace, QuakeWorld, QuakePMove, QuakeNet, QuakeClient;

const
  BotMaxSkill = 3;

type
  { Something the bot may see: an enemy (Id a player number, or another
    number kept while the enemy lives) or an item (Id kept while it lies
    there, Def its item) }
  TBotThing = record
    Id: PtrInt;
    Pos: TVector3;
    Def: PQuakeItemDef;
  end;

  { What a bot knows this frame (Quake coordinates): filled, then Think }
  TBotSenses = class
  public
    { False: no map or no player yet, nothing to do }
    Ready: Boolean;
    Origin, Mins, Maxs: TVector3;
    ViewHeight: Single;
    Dead: Boolean;
    Stats: TQuakePlayerStats;
    { The enemies are players (deathmatch), else monsters }
    EnemiesArePlayers: Boolean;
    { Weapons it owns can't be picked again (dmflags) }
    WeaponsStay: Boolean;
    Enemies, Items: array of TBotThing;
    EnemyCount, ItemCount: Integer;
    procedure Clear;
    procedure AddEnemy(const Id: PtrInt; const Pos: TVector3);
    procedure AddItem(const Id: PtrInt; const Pos: TVector3; const Def: PQuakeItemDef);
    function FindEnemy(const Id: PtrInt; out Pos: TVector3): Boolean;
    function FindItem(const Id: PtrInt; out Thing: TBotThing): Boolean;
    { A box trace that doesn't hit the bot's own player }
    function Trace(const Start, Stop, AMins, AMaxs: TVector3; const Mask: Integer): TQuakeTrace; virtual; abstract;
    function PointContents(const P: TVector3): Integer; virtual; abstract;
  end;

  { Senses read from the server's world (a bot of the hosting game) }
  TWorldBotSenses = class(TBotSenses)
  strict private
    FWorld: TQuakeWorld;
    FIgnore: TObject;
  public
    procedure Fill(const World: TQuakeWorld; const Me: TQuakePlayer);
    function Trace(const Start, Stop, AMins, AMaxs: TVector3; const Mask: Integer): TQuakeTrace; override;
    function PointContents(const P: TVector3): Integer; override;
  end;

  { Senses read from a client: its last snapshot and predicted player; the
    map for sight lines (World: only its brushes matter, a joining game's
    ClientOnly world has them) }
  TClientBotSenses = class(TBotSenses)
  strict private
    FWorld: TQuakeWorld;
    FIgnore: TObject;
    { Ammo seen last of each type (-1: never seen) }
    FKnownAmmo: array[TAmmoType] of Integer;
  public
    constructor Create;
    { Ignore: the player's own box in World, if it has one there }
    procedure Fill(const World: TQuakeWorld; const Client: TQuakeClient; const PM: TQuakePMove;
      const Ignore: TObject);
    function Trace(const Start, Stop, AMins, AMaxs: TVector3; const Mask: Integer): TQuakeTrace; override;
    function PointContents(const P: TVector3): Integer; override;
  end;

  TQuakeBot = class
  strict private
    FNumber, FSkill: Integer;
    FRandom: Cardinal;
    { The enemy (a player number, or a monster compared only by identity:
      never dereferenced after this frame), where it was seen last, and for
      how long it has been in sight }
    FEnemyId: PtrInt;
    FEnemyIsPlayer: Boolean;
    FEnemyVisible: Boolean;
    FEnemyPos: TVector3;
    FEnemySeen: Single;
    FLastSeenPos: TVector3;
    FLastSeenTime: Single;
    { An item goal: its Id (-1: none), one skipped after getting stuck on
      the way, and its seconds left }
    FGoalItem, FSkipItem: PtrInt;
    FSkipTime: Single;
    FGoalText: String;
    FSightTimer, FAimTimer, FStrafeTimer, FWeaponTimer, FProbeTimer: Single;
    FAimErrYaw, FAimErrPitch: Single;
    FStrafeDir: Single;
    FWanderYaw: Single;
    { Stuck test: the position 0.5 s ago }
    FStuckTimer, FJumpTimer: Single;
    FStuckPos: TVector3;
    FStuckCount: Integer;
    FWeaponRequest: Integer;
    FShots: Integer;
    FPrevFire: Boolean;
    { Hurt lately: looks all around (no front cone) }
    FHealthBefore: Integer;
    { Health and weapon at the last Think (Describe) }
    FLastHealth, FWeapon: Integer;
    FAlertTime: Single;
    function NextRandom: Single;
    function RandomRange(const A, B: Single): Single;
    procedure FindEnemy(const S: TBotSenses; const Eye: TVector3);
    procedure FindItem(const S: TBotSenses; const Eye: TVector3);
    function Visible(const S: TBotSenses; const Eye, Target: TVector3): Boolean;
    function SafeStep(const S: TBotSenses; const DirYaw, Dist: Single): Single;
    procedure TurnTo(const WantYaw, WantPitch, Dt: Single);
    procedure MoveTo(const S: TBotSenses; const Point: TVector3; const Dt: Single);
    procedure Wander(const S: TBotSenses; const Dt: Single);
  public
    { This frame's usercmd (moves -1..1, Quake degrees; pitch up positive) }
    Forward, Side, Yaw, Pitch: Single;
    Jump, Fire: Boolean;
    constructor Create(const ANumber, ASkill: Integer; const AYaw: Single);
    { Decide this frame's command from what S tells }
    procedure Think(const S: TBotSenses; const Dt: Single);
    { A weapon slot to ask the server for ("weapon N"), once }
    function TakeWeaponRequest(out Slot: Integer): Boolean;
    { One line for the V log (health and weapon of the last Think) }
    function Describe: String;
    { View direction of Yaw / Pitch (Quake coordinates) }
    function ViewDir: TVector3;
    property Skill: Integer read FSkill;
    property StuckCount: Integer read FStuckCount;
    property Shots: Integer read FShots;
  end;

{ Pure helpers (unit tests) }
{ A - B in -180 .. 180 }
function BotAngleDiff(const A, B: Single): Single;
{ Cur turned towards Want by at most MaxStep degrees }
function BotTurn(const Cur, Want, MaxStep: Single): Single;
{ Seconds an enemy must be in sight before the first shot, aim spread in
  degrees and turn speed in degrees a second, by skill 0..3 }
function BotReactionTime(const Skill: Integer): Single;
function BotAimSpread(const Skill: Integer): Single;
function BotTurnSpeed(const Skill: Integer): Single;
{ The weapon slot a bot wants at Dist from its enemy: the best one it owns
  with ammo, no splash weapons close by }
function BotWeaponChoice(const Stats: TQuakePlayerStats; const Dist: Single): Integer;
{ How much the bot wants an item (0: not at all); WeaponsStay: weapons it
  owns can't be picked again }
function BotItemWorth(const Def: TQuakeItemDef; const Stats: TQuakePlayerStats;
  const WeaponsStay: Boolean): Single;
{ The item whose model a snapshot entity shows (nil: none) }
function ItemDefOfModel(const ModelPath: String): PQuakeItemDef;

implementation

uses
  QuakeBsp, QuakeSettings, QuakeLight;

function BotAngleDiff(const A, B: Single): Single;
begin
  Result := A - B;
  Result := Result - 360 * Floor((Result + 180) / 360);
end;

function BotTurn(const Cur, Want, MaxStep: Single): Single;
var
  D: Single;
begin
  D := BotAngleDiff(Want, Cur);
  if Abs(D) <= MaxStep then
    Result := Want
  else
    Result := Cur + Sign(D) * MaxStep;
  Result := Result - 360 * Floor(Result / 360);
end;

function BotReactionTime(const Skill: Integer): Single;
begin
  Result := 0.7 - 0.15 * EnsureRange(Skill, 0, BotMaxSkill);
end;

function BotAimSpread(const Skill: Integer): Single;
begin
  Result := 8 - 2 * EnsureRange(Skill, 0, BotMaxSkill);
end;

function BotTurnSpeed(const Skill: Integer): Single;
begin
  Result := 270 + 150 * EnsureRange(Skill, 0, BotMaxSkill);
end;

function BotWeaponChoice(const Stats: TQuakePlayerStats; const Dist: Single): Integer;
const
  { Best first: BFG, rockets, rail, hyperblaster, chaingun, super shotgun,
    machinegun, shotgun, grenades, blaster }
  Order: array[0..9] of Integer = (10, 7, 9, 8, 5, 3, 4, 2, 6, 1);
var
  I, Slot: Integer;
  Def: TQuakeWeaponDef;
begin
  for I := Low(Order) to High(Order) do
  begin
    Slot := Order[I];
    if (Stats.WeaponMask and (1 shl Slot)) = 0 then
      Continue;
    Def := WeaponDefs[Slot];
    if (Def.AmmoType <> atNone) and (Stats.Ammo[Def.AmmoType] < Max(1, Def.AmmoPerShot)) then
      Continue;
    { Splash hurts the bot too close by; the BFG takes long to fly }
    if (Slot in [6, 7]) and (Dist < 160) then
      Continue;
    if (Slot = 10) and (Dist < 300) then
      Continue;
    if (Slot = 6) and (Dist > 800) then
      Continue;
    if (Slot = 3) and (Dist > 600) then
      Continue;
    Exit(Slot);
  end;
  Result := 1;
end;

function BotItemWorth(const Def: TQuakeItemDef; const Stats: TQuakePlayerStats;
  const WeaponsStay: Boolean): Single;
var
  Slot: Integer;
begin
  Result := 0;
  case Def.Category of
    icWeapon:
      begin
        Slot := Def.Weapon;
        if (Slot >= 1) and (Slot <= 31) and ((Stats.WeaponMask and (1 shl Slot)) = 0) then
          Result := 3
        else
        if not WeaponsStay then
          Result := 0.4;
      end;
    icAmmo:
      if Stats.Ammo[Def.AmmoType] < Stats.MaxAmmo[Def.AmmoType] then
        Result := 0.8;
    icHealth:
      if (Def.ClassName = 'item_health_mega') or (Def.ClassName = 'item_adrenaline') or
         (Def.ClassName = 'item_ancient_head') then
        Result := 2
      else
      if Def.ClassName = 'item_health_small' then
        Result := 0.5
      else
      if Stats.Health < Stats.MaxHealth then
        Result := 1 + (Stats.MaxHealth - Stats.Health) / 25;
    icArmor:
      if Stats.Armor < 200 then
      begin
        if Def.ClassName = 'item_armor_shard' then
          Result := 0.5
        else
          Result := 1.5;
      end;
    icPowerup:
      if (Def.ClassName = 'item_quad') or (Def.ClassName = 'item_invulnerability') then
        Result := 2.5
      else
        Result := 1;
    icKey:
      Result := 0;
  end;
end;

{ TBotSenses }

procedure TBotSenses.Clear;
begin
  Ready := False;
  Dead := False;
  EnemyCount := 0;
  ItemCount := 0;
end;

procedure TBotSenses.AddEnemy(const Id: PtrInt; const Pos: TVector3);
begin
  if EnemyCount = Length(Enemies) then
    SetLength(Enemies, 2 * EnemyCount + 8);
  Enemies[EnemyCount].Id := Id;
  Enemies[EnemyCount].Pos := Pos;
  Enemies[EnemyCount].Def := nil;
  Inc(EnemyCount);
end;

procedure TBotSenses.AddItem(const Id: PtrInt; const Pos: TVector3; const Def: PQuakeItemDef);
begin
  if ItemCount = Length(Items) then
    SetLength(Items, 2 * ItemCount + 16);
  Items[ItemCount].Id := Id;
  Items[ItemCount].Pos := Pos;
  Items[ItemCount].Def := Def;
  Inc(ItemCount);
end;

function TBotSenses.FindEnemy(const Id: PtrInt; out Pos: TVector3): Boolean;
var
  I: Integer;
begin
  for I := 0 to EnemyCount - 1 do
    if Enemies[I].Id = Id then
    begin
      Pos := Enemies[I].Pos;
      Exit(True);
    end;
  Pos := TVector3.Zero;
  Result := False;
end;

function TBotSenses.FindItem(const Id: PtrInt; out Thing: TBotThing): Boolean;
var
  I: Integer;
begin
  for I := 0 to ItemCount - 1 do
    if Items[I].Id = Id then
    begin
      Thing := Items[I];
      Exit(True);
    end;
  Thing := Default(TBotThing);
  Result := False;
end;

{ TWorldBotSenses }

procedure TWorldBotSenses.Fill(const World: TQuakeWorld; const Me: TQuakePlayer);
var
  P: TQuakePlayer;
  M: TQuakeMonster;
  Pick: TQuakePickup;
  I: Integer;
begin
  Clear;
  FWorld := World;
  FIgnore := nil;
  if (World = nil) or (World.Bsp = nil) or (Me = nil) or (Me.PM = nil) then
    Exit;
  Ready := True;
  FIgnore := Me.PM;
  Origin := Me.PM.Origin;
  Mins := Me.PM.Mins;
  Maxs := Me.PM.Maxs;
  ViewHeight := Me.PM.ViewHeight;
  Dead := Me.Dead;
  Stats := Me.Stats;
  EnemiesArePlayers := Deathmatch;
  WeaponsStay := DMFlag(DF_WEAPONS_STAY);
  if Deathmatch then
  begin
    for P in World.Players do
      if (P <> Me) and not P.Dead and (P.PM <> nil) and not (P.Local and NoTarget) then
        AddEnemy(P.Number, P.PM.Origin);
  end else
    for M in World.Monsters do
      if M.IsAlive and not M.Dormant and not M.GoodGuy and (M.Transform <> nil) and M.Transform.Exists then
        AddEnemy(PtrInt(M), M.Origin + (M.BoxMins + M.ShotBoxMaxs) * 0.5);
  for I := 0 to World.Pickups.Count - 1 do
  begin
    Pick := World.Pickups[I];
    if not Pick.Collected and (Pick.Def <> nil) then
      AddItem(I, CgeToQuake(Pick.Origin), Pick.Def);
  end;
end;

function TWorldBotSenses.Trace(const Start, Stop, AMins, AMaxs: TVector3; const Mask: Integer): TQuakeTrace;
begin
  Result := FWorld.WorldTrace(Start, Stop, AMins, AMaxs, Mask, FIgnore);
end;

function TWorldBotSenses.PointContents(const P: TVector3): Integer;
begin
  Result := FWorld.Bsp.PointContents(P);
end;

{ TClientBotSenses }

function ItemDefOfModel(const ModelPath: String): PQuakeItemDef;
var
  I: Integer;
begin
  if ModelPath <> '' then
    for I := Low(ItemDefs) to High(ItemDefs) do
      if SameText(ItemDefs[I].Model, ModelPath) then
        Exit(@ItemDefs[I]);
  Result := nil;
end;

constructor TClientBotSenses.Create;
var
  A: TAmmoType;
begin
  inherited Create;
  for A := Low(TAmmoType) to High(TAmmoType) do
    FKnownAmmo[A] := -1;
end;

procedure TClientBotSenses.Fill(const World: TQuakeWorld; const Client: TQuakeClient; const PM: TQuakePMove;
  const Ignore: TObject);
var
  F: TNetFrame;
  E: TNetEntityState;
  Def: PQuakeItemDef;
  A: TAmmoType;
  Weapon: Integer;
begin
  Clear;
  FWorld := World;
  FIgnore := Ignore;
  if (World = nil) or (World.Bsp = nil) or (Client = nil) or (PM = nil) or not Client.Frame.Valid then
    Exit;
  F := Client.Frame;
  Ready := True;
  Origin := PM.Origin;
  Mins := PM.Mins;
  Maxs := PM.Maxs;
  ViewHeight := PM.ViewHeight;
  Dead := (F.Player.PmType <> NetPmNormal) or (F.Player.Stats[StatHealth] <= 0);
  EnemiesArePlayers := Client.Deathmatch;
  WeaponsStay := False;

  { The stats a snapshot carries }
  Stats := Default(TQuakePlayerStats);
  Stats.Health := F.Player.Stats[StatHealth];
  Stats.MaxHealth := 100;
  Stats.Armor := F.Player.Stats[StatArmor];
  Stats.ArmorType := F.Player.Stats[StatArmorType];
  Weapon := F.Player.Stats[StatWeapon];
  Stats.CurrentWeapon := Weapon;
  Stats.WeaponMask := Cardinal(Word(F.Player.Stats[StatWeaponsLow])) or
    (Cardinal(Word(F.Player.Stats[StatWeaponsHigh])) shl 16);
  Stats.Keys := Cardinal(Word(F.Player.Stats[StatKeysLow])) or
    (Cardinal(Word(F.Player.Stats[StatKeysHigh])) shl 16);
  if (Weapon >= Low(WeaponDefs)) and (Weapon <= High(WeaponDefs)) and
     (WeaponDefs[Weapon].AmmoType <> atNone) and (F.Player.Stats[StatAmmo] >= 0) then
    FKnownAmmo[WeaponDefs[Weapon].AmmoType] := F.Player.Stats[StatAmmo];
  for A := Low(TAmmoType) to High(TAmmoType) do
  begin
    Stats.MaxAmmo[A] := 200;
    { Never seen: assume some (the server changes away from an empty gun) }
    if FKnownAmmo[A] >= 0 then
      Stats.Ammo[A] := FKnownAmmo[A]
    else
      Stats.Ammo[A] := 50;
  end;

  for E in F.Entities do
  begin
    if (E.Number >= 1) and (E.Number <= MaxNetClients) then
    begin
      { Another living player (the dead aren't sent) }
      if Client.Deathmatch then
        AddEnemy(E.Number, E.Origin);
      Continue;
    end;
    if (E.Effects and NetEfRotate) = 0 then
      Continue;
    Def := ItemDefOfModel(Client.ModelNames[E.ModelIndex]);
    if Def <> nil then
      AddItem(E.Number, E.Origin, Def);
  end;
end;

function TClientBotSenses.Trace(const Start, Stop, AMins, AMaxs: TVector3; const Mask: Integer): TQuakeTrace;
begin
  Result := FWorld.WorldTrace(Start, Stop, AMins, AMaxs, Mask, FIgnore);
end;

function TClientBotSenses.PointContents(const P: TVector3): Integer;
begin
  Result := FWorld.Bsp.PointContents(P);
end;

{ TQuakeBot }

constructor TQuakeBot.Create(const ANumber, ASkill: Integer; const AYaw: Single);
begin
  inherited Create;
  FNumber := ANumber;
  FSkill := EnsureRange(ASkill, 0, BotMaxSkill);
  { Its own random numbers (xorshift): bots don't change the game's.
    The seed wraps at 32 bits on purpose (bot 2 and up overflowed and raised
    a range check error in debug builds) }
  FRandom := Cardinal((QWord(Cardinal(ANumber)) * 2654435761 + 12345) and $FFFFFFFF);
  if FRandom = 0 then
    FRandom := 1;
  Yaw := AYaw;
  FWanderYaw := AYaw;
  FGoalItem := -1;
  FSkipItem := -1;
  FStrafeDir := 1;
end;

{$push}{$R-}{$Q-} { xorshift: 32-bit wrap-around is intended }
function TQuakeBot.NextRandom: Single;
begin
  FRandom := FRandom xor (FRandom shl 13);
  FRandom := FRandom xor (FRandom shr 17);
  FRandom := FRandom xor (FRandom shl 5);
  Result := (FRandom and $FFFFFF) / $1000000;
end;
{$pop}

function TQuakeBot.RandomRange(const A, B: Single): Single;
begin
  Result := A + (B - A) * NextRandom;
end;

function TQuakeBot.ViewDir: TVector3;
var
  Y, P: Single;
begin
  Y := DegToRad(Yaw);
  P := DegToRad(Pitch);
  Result := Vector3(Cos(P) * Cos(Y), Cos(P) * Sin(Y), Sin(P));
end;

function TQuakeBot.Visible(const S: TBotSenses; const Eye, Target: TVector3): Boolean;
var
  T: TQuakeTrace;
begin
  T := S.Trace(Eye, Target, TVector3.Zero, TVector3.Zero, MASK_OPAQUE);
  Result := not T.StartSolid and (T.Fraction >= 1);
end;

procedure TQuakeBot.FindEnemy(const S: TBotSenses; const Eye: TVector3);
var
  BestDist, D: Single;
  BestId: PtrInt;
  BestPos, Delta, Facing: TVector3;
  Found: Boolean;
  I: Integer;

  { In the front cone, close by or the enemy it has now }
  function Considered(const Pos: TVector3; const Current: Boolean): Boolean;
  begin
    Delta := Pos - Eye;
    D := Delta.Length;
    if D > 2048 then
      Exit(False);
    if Current or (D < 256) or (FAlertTime > 0) then
      Exit(True);
    Delta := Delta / Max(D, 1);
    Result := TVector3.DotProduct(Delta, Facing) > -0.2;
  end;

begin
  Facing := Vector3(Cos(DegToRad(Yaw)), Sin(DegToRad(Yaw)), 0);
  BestDist := MaxSingle;
  BestId := 0;
  BestPos := TVector3.Zero;
  Found := False;
  for I := 0 to S.EnemyCount - 1 do
  begin
    if not Considered(S.Enemies[I].Pos, S.Enemies[I].Id = FEnemyId) then
      Continue;
    if (D < BestDist) and Visible(S, Eye, S.Enemies[I].Pos) then
    begin
      BestDist := D;
      BestId := S.Enemies[I].Id;
      BestPos := S.Enemies[I].Pos;
      Found := True;
    end;
  end;

  if Found then
  begin
    { A new enemy: the reaction time starts again }
    if (BestId <> FEnemyId) or not FEnemyVisible then
      FEnemySeen := 0;
    FEnemyId := BestId;
    FEnemyIsPlayer := S.EnemiesArePlayers;
    FEnemyVisible := True;
    FEnemyPos := BestPos;
    FLastSeenPos := BestPos;
    FLastSeenTime := 3;
  end else
  begin
    FEnemyVisible := False;
    FEnemyId := 0;
  end;
end;

procedure TQuakeBot.FindItem(const S: TBotSenses; const Eye: TVector3);
var
  I: Integer;
  Best: PtrInt;
  Worth, Score, BestScore, Dist: Single;
  Pos, Feet: TVector3;
begin
  Feet := S.Origin + Vector3(0, 0, S.Mins.Z);
  Best := -1;
  BestScore := 0;
  for I := 0 to S.ItemCount - 1 do
  begin
    if S.Items[I].Id = FSkipItem then
      Continue;
    Pos := S.Items[I].Pos;
    Dist := (Pos - Feet).Length;
    { Close enough, and not on a ledge above a step }
    if (Dist > 1024) or (Pos.Z - Feet.Z > 40) then
      Continue;
    Worth := BotItemWorth(S.Items[I].Def^, S.Stats, S.WeaponsStay);
    if Worth <= 0 then
      Continue;
    Score := Worth / (1 + Dist / 256);
    if (Score > BestScore) and Visible(S, Eye, Pos + Vector3(0, 0, 8)) then
    begin
      BestScore := Score;
      Best := S.Items[I].Id;
    end;
  end;
  FGoalItem := Best;
end;

function TQuakeBot.SafeStep(const S: TBotSenses; const DirYaw, Dist: Single): Single;
var
  Org, Dir, Stop: TVector3;
  T, Down: TQuakeTrace;
  Contents: Integer;
begin
  { How far it can walk that way (0..1 of Dist): stopped by walls, and 0
    when the ground there is a drop deeper than 200 or lava / slime }
  Org := S.Origin;
  Dir := Vector3(Cos(DegToRad(DirYaw)), Sin(DegToRad(DirYaw)), 0);
  { Steps: the box is lifted by a step's height }
  T := S.Trace(Org + Vector3(0, 0, 18), Org + Vector3(0, 0, 18) + Dir * Dist,
    S.Mins, S.Maxs, MASK_PLAYERSOLID);
  if T.StartSolid then
    T := S.Trace(Org, Org + Dir * Dist, S.Mins, S.Maxs, MASK_PLAYERSOLID);
  Result := T.Fraction;
  if Result <= 0 then
    Exit;
  { The ground in front of the box's leading edge }
  Stop := T.EndPos + Dir * 16;
  Down := S.Trace(Stop, Stop - Vector3(0, 0, 220), S.Mins, S.Maxs, MASK_PLAYERSOLID);
  if Down.StartSolid then
    Exit;
  if Down.Fraction >= 1 then
    Exit(0);
  Contents := S.PointContents(Down.EndPos + Vector3(0, 0, S.Mins.Z + 1));
  if (Contents and (CONTENTS_LAVA or CONTENTS_SLIME)) <> 0 then
    Exit(0);
end;

procedure TQuakeBot.TurnTo(const WantYaw, WantPitch, Dt: Single);
var
  Step: Single;
begin
  Step := BotTurnSpeed(FSkill) * Dt;
  Yaw := BotTurn(Yaw, WantYaw, Step);
  if Abs(WantPitch - Pitch) <= Step then
    Pitch := WantPitch
  else
    Pitch := Pitch + Sign(WantPitch - Pitch) * Step;
  Pitch := EnsureRange(Pitch, -80, 80);
end;

procedure TQuakeBot.MoveTo(const S: TBotSenses; const Point: TVector3; const Dt: Single);
var
  Delta: TVector3;
  WantYaw: Single;
begin
  Delta := Point - S.Origin;
  WantYaw := RadToDeg(ArcTan2(Delta.Y, Delta.X));
  TurnTo(WantYaw, 0, Dt);
  if Abs(BotAngleDiff(WantYaw, Yaw)) < 45 then
    Forward := 1
  else
    Forward := 0.2;
  Side := 0;
end;

procedure TQuakeBot.Wander(const S: TBotSenses; const Dt: Single);
var
  I: Integer;
  Y, Score, BestScore, BestYaw: Single;
begin
  FProbeTimer := FProbeTimer - Dt;
  if FProbeTimer <= 0 then
  begin
    FProbeTimer := 0.3;
    if SafeStep(S, FWanderYaw, 96) < 0.7 then
    begin
      { Blocked: the most open of 8 directions, rather ahead than back }
      BestScore := -1;
      BestYaw := FWanderYaw + 180;
      for I := 0 to 7 do
      begin
        Y := FWanderYaw + I * 45 + RandomRange(-15, 15);
        Score := SafeStep(S, Y, 192) + RandomRange(0, 0.2);
        if Abs(BotAngleDiff(Y, FWanderYaw + 180)) < 50 then
          Score := Score - 0.3;
        if Score > BestScore then
        begin
          BestScore := Score;
          BestYaw := Y;
        end;
      end;
      FWanderYaw := BestYaw - 360 * Floor(BestYaw / 360);
    end else
    if NextRandom < 0.05 then
      FWanderYaw := FWanderYaw + RandomRange(-60, 60);
  end;
  TurnTo(FWanderYaw, 0, Dt);
  if Abs(BotAngleDiff(FWanderYaw, Yaw)) < 60 then
    Forward := 1
  else
    Forward := 0;
  Side := 0;
end;

procedure TQuakeBot.Think(const S: TBotSenses; const Dt: Single);
var
  Eye, Delta, Target, Flat, Pos: TVector3;
  Dist, WantYaw, WantPitch, MoveYaw: Single;
  Slot: Integer;
  Goal: TBotThing;
  Moving: Boolean;

  function YawOfMove: Single;
  begin
    { Quake's side move is to the right: yaw - 90 }
    Result := Yaw + RadToDeg(ArcTan2(-Side, Forward));
  end;

  procedure SkipGoal;
  begin
    if FGoalItem >= 0 then
    begin
      FSkipItem := FGoalItem;
      FSkipTime := 5;
    end;
    FGoalItem := -1;
    FLastSeenTime := 0;
  end;

begin
  Forward := 0;
  Side := 0;
  Jump := False;
  Fire := False;
  if not S.Ready then
    Exit;
  FLastHealth := S.Stats.Health;
  FWeapon := S.Stats.CurrentWeapon;
  if S.Dead then
  begin
    { Fire respawns it (deathmatch); a new life forgets the old one }
    Fire := True;
    FEnemyId := 0;
    FEnemyVisible := False;
    FLastSeenTime := 0;
    FGoalItem := -1;
    FGoalText := 'dead';
    FPrevFire := False;
    Pitch := 0;
    Exit;
  end;
  Eye := S.Origin + Vector3(0, 0, S.ViewHeight);
  FWeaponTimer := FWeaponTimer - Dt;
  FSkipTime := FSkipTime - Dt;
  FAlertTime := FAlertTime - Dt;
  { Hurt by something it doesn't see: turn around and look everywhere }
  if (S.Stats.Health < FHealthBefore) and not FEnemyVisible then
  begin
    FAlertTime := 2;
    FSightTimer := 0;
    FWanderYaw := Yaw + 180;
    FWanderYaw := FWanderYaw - 360 * Floor(FWanderYaw / 360);
    FProbeTimer := 0.5;
    FLastSeenTime := 0;
  end;
  FHealthBefore := S.Stats.Health;
  if FSkipTime <= 0 then
    FSkipItem := -1;

  { Look around 10 times a second }
  FSightTimer := FSightTimer - Dt;
  if FSightTimer <= 0 then
  begin
    FSightTimer := 0.1;
    FindEnemy(S, Eye);
    if not FEnemyVisible then
      FindItem(S, Eye);
  end;

  if FEnemyVisible then
  begin
    FGoalText := 'fight';
    FEnemySeen := FEnemySeen + Dt;
    { A player is followed between looks; a monster is aimed at where the
      last look saw it }
    Target := FEnemyPos;
    if FEnemyIsPlayer and S.FindEnemy(FEnemyId, Pos) then
      Target := Pos;
    Delta := Target - Eye;
    Dist := Delta.Length;
    FAimTimer := FAimTimer - Dt;
    if FAimTimer <= 0 then
    begin
      FAimTimer := RandomRange(0.3, 0.6);
      FAimErrYaw := RandomRange(-1, 1) * BotAimSpread(FSkill);
      FAimErrPitch := RandomRange(-0.5, 0.5) * BotAimSpread(FSkill);
    end;
    WantYaw := RadToDeg(ArcTan2(Delta.Y, Delta.X)) + FAimErrYaw;
    WantPitch := RadToDeg(ArcTan2(Delta.Z, Sqrt(Sqr(Delta.X) + Sqr(Delta.Y)))) + FAimErrPitch;
    TurnTo(WantYaw, WantPitch, Dt);
    Slot := BotWeaponChoice(S.Stats, Dist);
    if (Slot <> S.Stats.CurrentWeapon) and (FWeaponTimer <= 0) then
    begin
      FWeaponRequest := Slot;
      FWeaponTimer := 2;
    end;
    Fire := (FEnemySeen >= BotReactionTime(FSkill)) and
      (Abs(BotAngleDiff(WantYaw, Yaw)) < 10) and (Abs(WantPitch - Pitch) < 10);
    { Strafe, changing side now and then; closer when far, back when close }
    FStrafeTimer := FStrafeTimer - Dt;
    if FStrafeTimer <= 0 then
    begin
      FStrafeTimer := RandomRange(0.6, 1.6);
      if NextRandom < 0.6 then
        FStrafeDir := -FStrafeDir;
    end;
    if Dist > 500 then
      Forward := 1
    else
    if Dist < 160 then
      Forward := -1;
    Side := FStrafeDir;
    { Not into walls, drops or lava: the other side, else stand }
    if SafeStep(S, YawOfMove, 64) < 0.5 then
    begin
      FStrafeDir := -FStrafeDir;
      Side := FStrafeDir;
      if SafeStep(S, YawOfMove, 64) < 0.5 then
      begin
        Side := 0;
        if SafeStep(S, YawOfMove, 64) < 0.5 then
          Forward := 0;
      end;
    end;
  end else
  begin
    FEnemySeen := 0;
    FLastSeenTime := FLastSeenTime - Dt;
    if FLastSeenTime > 0 then
    begin
      { Where the enemy went out of sight }
      FGoalText := 'last seen';
      MoveTo(S, FLastSeenPos, Dt);
      Flat := FLastSeenPos - S.Origin;
      if Sqr(Flat.X) + Sqr(Flat.Y) < Sqr(48) then
        FLastSeenTime := 0;
    end else
    if (FGoalItem >= 0) and S.FindItem(FGoalItem, Goal) then
    begin
      FGoalText := Goal.Def^.ClassName;
      MoveTo(S, Goal.Pos, Dt);
    end else
    begin
      FGoalItem := -1;
      FGoalText := 'wander';
      Wander(S, Dt);
    end;
    { A goal over a drop or lava is given up }
    if (FGoalText <> 'wander') and (Forward > 0) and (SafeStep(S, Yaw, 64) <= 0) then
    begin
      Forward := 0;
      SkipGoal;
    end;
  end;
  MoveYaw := YawOfMove;

  { Stuck: moving but not 16 units further in half a second: jump, turn,
    and give up the goal }
  Moving := Abs(Forward) + Abs(Side) > 0.5;
  FStuckTimer := FStuckTimer - Dt;
  if FStuckTimer <= 0 then
  begin
    Flat := S.Origin - FStuckPos;
    if Moving and (Sqr(Flat.X) + Sqr(Flat.Y) < Sqr(16)) then
    begin
      Inc(FStuckCount);
      FJumpTimer := 0.3;
      FWanderYaw := MoveYaw + RandomRange(90, 270);
      FWanderYaw := FWanderYaw - 360 * Floor(FWanderYaw / 360);
      FProbeTimer := 0;
      FStrafeDir := -FStrafeDir;
      SkipGoal;
    end;
    FStuckPos := S.Origin;
    FStuckTimer := 0.5;
  end;
  if FJumpTimer > 0 then
  begin
    FJumpTimer := FJumpTimer - Dt;
    Jump := True;
  end;
  if Fire and not FPrevFire then
    Inc(FShots);
  FPrevFire := Fire;
end;

function TQuakeBot.TakeWeaponRequest(out Slot: Integer): Boolean;
begin
  Slot := FWeaponRequest;
  Result := Slot <> 0;
  FWeaponRequest := 0;
end;

function TQuakeBot.Describe: String;
var
  Enemy: String;
begin
  if not FEnemyVisible then
    Enemy := 'none'
  else
  if FEnemyIsPlayer then
    Enemy := Format('Player %d (in sight %.1f s)', [Integer(FEnemyId), FEnemySeen], DefaultFormatSettings)
  else
    Enemy := Format('a monster (in sight %.1f s)', [FEnemySeen], DefaultFormatSettings);
  Result := Format('skill %d, health %d, weapon %d, enemy %s, goal %s, shots %d, stuck %d',
    [FSkill, FLastHealth, FWeapon, Enemy, FGoalText, FShots, FStuckCount]);
end;

end.
