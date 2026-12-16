unit Weather.Sound;

// Звуки погоды. Все звуки синтезируются один раз при первом включении
// (файлов нет, как и картинок): петли дождя, ветра, града, капели, цикад
// и разовый раскат грома. В кадре — только громкости по силе слоёв.
// Вывод закрывается, когда звук выключен, на паузе или всё затихло.

interface

uses
  Havo.Audio, Weather.Scene, Weather.Director;

type
  TWeatherSound = class
  private const
    SampleRate = 48000;
    SilentClose = 3;         // с тишины до закрытия устройства
  private
    FDirector: TWeatherDirector;
    FScene: TWeatherScene;
    FMixer: TAudioMixer;
    FOutput: TAudioOutput;
    FEnabled: Boolean;
    FRain, FWind, FHail, FDrips, FCicadas, FThunder: Integer;
    FStrikes: Integer;
    FThunderDelay: Single;   // < 0 — грома не ждём
    FSilentTime: Single;
    procedure Build;
    procedure SetEnabled(const AValue: Boolean);
    procedure SetVolume(const AValue: Single);
    function GetVolume: Single;
  public
    constructor Create(const ADirector: TWeatherDirector; const AScene: TWeatherScene);
    destructor Destroy; override;
    /// Поток интерфейса, каждый кадр
    procedure Update(const ADeltaTime: Single);
    property Enabled: Boolean read FEnabled write SetEnabled;
    property Volume: Single read GetVolume write SetVolume;
  end;

implementation

uses
  System.Math, Weather.Presets, Weather.Rain;

type
  TSamples = TArray<Single>;

// Простейшие фильтры первого порядка: состояние хранит вызывающий
function LowPass(var AState: Single; const AInput, ACutoff: Single): Single; inline;
begin
  AState := AState + (1 - Exp(-2 * Pi * ACutoff / 48000)) * (AInput - AState);
  Result := AState;
end;

function Noise: Single; inline;
begin
  Result := Random * 2 - 1;
end;

// Шов петли: хвост длиной AFade кадров вплавляется в начало
function Seamless(const AData: TSamples; const AFrames, AFade: Integer): TSamples;
var
  K: Single;
begin
  Assert((AFade <= AFrames) and (Length(AData) >= (AFrames + AFade) * 2));
  Result := Copy(AData, 0, AFrames * 2);
  for var I := 0 to AFade - 1 do
  begin
    K := I / AFade;
    Result[I * 2] := AData[I * 2] * K + AData[(AFrames + I) * 2] * (1 - K);
    Result[I * 2 + 1] := AData[I * 2 + 1] * K + AData[(AFrames + I) * 2 + 1] * (1 - K);
  end;
end;

procedure Normalize(var AData: TSamples; const APeak: Single);
var
  Peak: Single;
begin
  Peak := 0;
  for var S in AData do
    Peak := Max(Peak, Abs(S));
  if Peak > 0 then
    for var I := 0 to High(AData) do
      AData[I] := AData[I] * APeak / Peak;
end;

// Дождь: шипение в полосе 400 Гц..5 кГц плюс частые щелчки капель
function SynthRain: TSamples;
const
  Frames = 4 * 48000;
  Fade = 48000 div 2;
var
  Data: TSamples;
  Lo, Hi, Env: array[0..1] of Single;
  X: Single;
begin
  SetLength(Data, (Frames + Fade) * 2);
  FillChar(Lo, SizeOf(Lo), 0);
  FillChar(Hi, SizeOf(Hi), 0);
  FillChar(Env, SizeOf(Env), 0);
  for var I := 0 to Frames + Fade - 1 do
    for var C := 0 to 1 do       // каналы независимы: звук «широкий»
    begin
      if Random < 70 / 48000 then
        Env[C] := 0.4 + Random * 0.6;
      Env[C] := Env[C] * 0.993;  // капля гаснет за ~3 мс
      X := Noise * (0.35 + Env[C]);
      X := LowPass(Lo[C], X, 5000) - LowPass(Hi[C], X, 400);
      Data[I * 2 + C] := X;
    end;
  Result := Seamless(Data, Frames, Fade);
  Normalize(Result, 0.6);
end;

// Ветер: низкий шум с медленными порывами; частоты порывов кратны длине петли
function SynthWind: TSamples;
const
  Frames = 10 * 48000;
  Fade = 48000;
var
  Brown, Lo: array[0..1] of Single;
  T, Gust: Single;
begin
  SetLength(Result, Frames * 2);
  FillChar(Brown, SizeOf(Brown), 0);
  FillChar(Lo, SizeOf(Lo), 0);
  for var I := 0 to Frames - 1 do
  begin
    T := I / Frames;
    for var C := 0 to 1 do
    begin
      Brown[C] := (Brown[C] + Noise * 0.05) * 0.998;
      Gust := 0.55 + 0.25 * Sin(2 * Pi * (2 * T + C * 0.15)) + 0.2 * Sin(2 * Pi * (5 * T + 0.3));
      Result[I * 2 + C] := LowPass(Lo[C], Brown[C], 600) * Gust;
    end;
  end;
  // Начало шума «разгоняется» из нуля: вплавляем конец в начало
  Result := Seamless(Result + Copy(Result, 0, 2 * Fade), Frames, Fade);
  Normalize(Result, 0.7);
end;

// Град: сухие короткие удары с призвуком
function SynthHail: TSamples;
const
  Frames = 3 * 48000;
var
  Env, Hi: array[0..1] of Single;
  Pitch: array[0..1] of Single;
begin
  SetLength(Result, Frames * 2);
  FillChar(Env, SizeOf(Env), 0);
  FillChar(Hi, SizeOf(Hi), 0);
  FillChar(Pitch, SizeOf(Pitch), 0);
  for var I := 0 to Frames - 1 do
    for var C := 0 to 1 do
    begin
      if Random < 30 / 48000 then
      begin
        Env[C] := 0.3 + Random * 0.7;
        Pitch[C] := 1800 + Random * 1600;
      end;
      Env[C] := Env[C] * 0.985;  // ~1,5 мс
      Result[I * 2 + C] := (Noise - LowPass(Hi[C], Noise, 1000)) * Env[C]
        + Sin(2 * Pi * Pitch[C] * I / 48000) * Env[C] * 0.6;
    end;
  // Удары короткие: шов петли не слышен и без вплавления
  Normalize(Result, 0.6);
end;

// Капель: редкие «плинки» — синус с подъёмом высоты и быстрым затуханием
function SynthDrips: TSamples;
const
  Frames = 6 * 48000;
  DropFrames = 48000 div 5;
var
  Start, F0, Pan, Phase, T, F, A: Single;
  Pos: Integer;
begin
  SetLength(Result, Frames * 2);
  for var D := 1 to 9 do
  begin
    Start := Random * (Frames - DropFrames);
    F0 := 700 + Random * 900;
    Pan := Random;
    Phase := 0;
    for var I := 0 to DropFrames - 1 do
    begin
      T := I / 48000;
      F := F0 * (1 + 0.8 * (1 - Exp(-T / 0.012)));
      Phase := Phase + 2 * Pi * F / 48000;
      A := Sin(Phase) * Exp(-T / 0.05) * Min(1, T * 2000);
      Pos := Round(Start) + I;
      Result[Pos * 2] := Result[Pos * 2] + A * (1 - Pan * 0.7);
      Result[Pos * 2 + 1] := Result[Pos * 2 + 1] + A * (0.3 + Pan * 0.7);
    end;
  end;
  Normalize(Result, 0.5);
end;

// Цикады в жару: высокий звон, нарезанный частыми импульсами, с волнами громкости
function SynthCicadas: TSamples;
const
  Frames = 6 * 48000;
var
  T, Pulse, Swell: Single;
  Rate: array[0..1] of Single;
  Pitch: array[0..1] of Single;
begin
  SetLength(Result, Frames * 2);
  Rate[0] := 48;   Rate[1] := 61;     // две «особи», слева и справа
  Pitch[0] := 4700; Pitch[1] := 5300;
  for var I := 0 to Frames - 1 do
  begin
    T := I / 48000;
    for var C := 0 to 1 do
    begin
      Pulse := Power(Abs(Sin(Pi * Rate[C] * T)), 6);
      Swell := 0.6 + 0.4 * Sin(2 * Pi * (I / Frames) * (2 + C));   // кратно петле
      Result[I * 2 + C] := Sin(2 * Pi * Pitch[C] * T) * (0.8 + Noise * 0.2) * Pulse * Swell;
    end;
  end;
  Normalize(Result, 0.3);
end;

// Гром: треск разряда и долгий низкий раскат с неровными перекатами
function SynthThunder: TSamples;
const
  Frames = 7 * 48000;
var
  Brown, Lo, Hi: array[0..1] of Single;
  Bumps: array[0..5] of Single;
  T, Env, Crack: Single;
begin
  SetLength(Result, Frames * 2);
  FillChar(Brown, SizeOf(Brown), 0);
  FillChar(Lo, SizeOf(Lo), 0);
  FillChar(Hi, SizeOf(Hi), 0);
  for var B := 0 to High(Bumps) do
    Bumps[B] := 0.2 + Random * 3.5;
  for var I := 0 to Frames - 1 do
  begin
    T := I / 48000;
    Env := Exp(-T / 2.2) * Min(1, T / 0.25);
    for var B := 0 to High(Bumps) do
      Env := Env + 0.5 * Exp(-T / 2.2) * Exp(-Sqr((T - Bumps[B]) / 0.25));
    Crack := Exp(-T / 0.08);
    for var C := 0 to 1 do
    begin
      Brown[C] := (Brown[C] + Noise * 0.08) * 0.999;
      Result[I * 2 + C] := LowPass(Lo[C], Brown[C], 160) * Env * 4
        + (Noise - LowPass(Hi[C], Noise, 1500)) * Crack * 0.5;
    end;
  end;
  Normalize(Result, 0.9);
end;

{ TWeatherSound }

constructor TWeatherSound.Create(const ADirector: TWeatherDirector; const AScene: TWeatherScene);
begin
  inherited Create;
  FDirector := ADirector;
  FScene := AScene;
  FThunderDelay := -1;
  FMixer := TAudioMixer.Create(SampleRate);
end;

destructor TWeatherSound.Destroy;
begin
  FOutput.Free;              // сначала остановить поток, потом микшер
  FMixer.Free;
  inherited;
end;

procedure TWeatherSound.Build;
begin
  // Около 0,3 с один раз; голоса добавляются до запуска вывода
  FRain := FMixer.AddLoop(TAudioClip.Create(SynthRain));
  FWind := FMixer.AddLoop(TAudioClip.Create(SynthWind));
  FHail := FMixer.AddLoop(TAudioClip.Create(SynthHail));
  FDrips := FMixer.AddLoop(TAudioClip.Create(SynthDrips));
  FCicadas := FMixer.AddLoop(TAudioClip.Create(SynthCicadas));
  FThunder := FMixer.AddOneShot(TAudioClip.Create(SynthThunder));
  FOutput := CreatePlatformOutput(FMixer);
end;

function TWeatherSound.GetVolume: Single;
begin
  Result := FMixer.Volume;
end;

procedure TWeatherSound.SetVolume(const AValue: Single);
begin
  FMixer.Volume := AValue;
end;

procedure TWeatherSound.SetEnabled(const AValue: Boolean);
begin
  if AValue = FEnabled then
    Exit;
  FEnabled := AValue;
  if FEnabled and (FOutput = nil) then
    Build;
  if not FEnabled and (FOutput <> nil) then
    FOutput.Stop;
  FSilentTime := 0;
end;

procedure TWeatherSound.Update(const ADeltaTime: Single);

  function Level(const AKind: TLayerKind): Single;
  var
    Layer: TWeatherLayer;
  begin
    Layer := FDirector.Layer(AKind);
    if Layer = nil then
      Result := 0
    else
      Result := Layer.Intensity;
  end;

var
  Lightning: TWeatherLayer;
  Strikes: Integer;
begin
  if not FEnabled or (FOutput = nil) then
    Exit;
  FMixer.SetGain(FRain, 0.8 * Level(lkRain));
  FMixer.SetGain(FHail, 0.6 * Level(lkHail));
  FMixer.SetGain(FCicadas, 0.35 * Level(lkSweat));
  // Ветер слышен от умеренного и сильнее; в метель — в полную силу
  FMixer.SetGain(FWind, 0.75 * EnsureRange((FScene.WindScale - 0.5) / 2.3, 0, 1));
  // Капель — пока тает сугроб
  if FScene.Cover.IsEmpty then
    FMixer.SetGain(FDrips, 0)
  else
    FMixer.SetGain(FDrips, 0.5 * EnsureRange((FScene.Cover.MeltRate - 1) / 5, 0, 1));
  // Гром — с задержкой после вспышки, как будто гроза в километре-двух
  Lightning := FDirector.Layer(lkLightning);
  if Lightning is TLightningLayer then
  begin
    Strikes := TLightningLayer(Lightning).Strikes;
    if Strikes <> FStrikes then
    begin
      FStrikes := Strikes;
      FThunderDelay := 0.4 + Random * 2.5;
    end;
  end;
  if FThunderDelay >= 0 then
  begin
    FThunderDelay := FThunderDelay - ADeltaTime;
    if FThunderDelay < 0 then
      FMixer.Trigger(FThunder, (0.5 + Random * 0.5) * FMixer.Volume);
  end;
  // Тишина — закрыть устройство; звук появился — открыть
  if FMixer.Silent and (FThunderDelay < 0) then
  begin
    FSilentTime := FSilentTime + ADeltaTime;
    if (FSilentTime > SilentClose) and FOutput.Running then
      FOutput.Stop;
  end
  else
  begin
    FSilentTime := 0;
    if not FOutput.Running then
      FOutput.Start;
  end;
end;

end.
