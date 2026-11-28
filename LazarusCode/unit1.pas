unit Unit1;

{ Caffenol Calculator - Lazarus/Free-Pascal-Portierung der SwiftUI-Version
  Die Oberflaeche wird komplett im Code aufgebaut (keine .lfm noetig).
  Optional: Datei "alarm.mp3" neben die Programmdatei legen
  (macOS-Bundle: Contents/Resources). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, StdCtrls, ExtCtrls,
  Spin, Process, Math
  {$IFDEF WINDOWS}, Windows, MMSystem{$ENDIF};

type
  TKippEvents = array of Integer;

  { TForm1 }

  TForm1 = class(TForm)
  public
    constructor Create(TheOwner: TComponent); override;
  private
    // UI
    cbRezept: TComboBox;
    lblPP: TLabel;
    spPP: TSpinEdit;
    edMl: TEdit;
    lblSoda, lblVitC, lblSalz, lblKaffee: TLabel;
    lblInfo, lblRest, lblNext, lblStatus: TLabel;
    btnMinus, btnPlus, btnStart, btnRecalc, btnQuit: TButton;
    tmr, tmrBeep: TTimer;

    // Timer-Zustand
    FRunning: Boolean;
    FRest, FGesamt: Integer;
    FStartDate: TDateTime;
    FEvents: TKippEvents;
    FIdx: Integer;
    FBeepsLeft: Integer;
    FWarned: Boolean;

    procedure BuildUI;
    function MakeLabel(const ACaption: string; ATop: Integer;
      ABold: Boolean; ASize: Integer = 0): TLabel;
    procedure MakeDivider(ATop: Integer);
    function MakeButton(const ACaption: string; ALeft, ATop, AWidth: Integer;
      AClick: TNotifyEvent): TButton;

    function RezeptIdx: Integer;
    function BasisWert: Double;
    function ZeitFaktor(AStufe: Integer): Double;
    function StufenBeschreibung(AStufe: Integer): string;
    function EntwicklungsZeitSekunden: Integer;
    function BuildEvents(ATotal: Integer): TKippEvents;
    function FormatZeit(ASek: Integer): string;

    procedure UpdateZutaten;
    procedure UpdateDisplay;
    procedure SetRezeptZeitVorgabe;

    function CurrentElapsed: Integer;
    procedure SyncKippIndex;
    procedure ExtendRest(ADelta: Integer);
    procedure VerkuerzeRest(ADelta: Integer);
    procedure Starte;
    procedure Stoppe(AFertig: Boolean);

    procedure WarnSound(const AMsg: string);
    procedure PlayAlarm;
    procedure BeepTimes(ACount: Integer);
    procedure NotifyKippen;
    procedure NotifyFertig;

    // Events
    procedure RezeptChanged(Sender: TObject);
    procedure PushPullChanged(Sender: TObject);
    procedure MlChanged(Sender: TObject);
    procedure MinusClick(Sender: TObject);
    procedure PlusClick(Sender: TObject);
    procedure StartStopClick(Sender: TObject);
    procedure RecalcClick(Sender: TObject);
    procedure QuitClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure BeepTimerTick(Sender: TObject);
  end;

var
  Form1: TForm1;

implementation

const
  REZEPTE: array[0..2] of string = (
    'Caffenol-C-L (Standentwicklung, ab ISO 400)',
    'Caffenol-C-M (Normalentwicklung, mittlere ISO z.B. 100)',
    'Caffenol-C-H (Schnellentwickler, hohe ISO, ab 400)');

procedure AddEv(var A: TKippEvents; V: Integer);
begin
  SetLength(A, Length(A) + 1);
  A[High(A)] := V;
end;

{ ---------- UI-Helfer ---------- }

function TForm1.MakeLabel(const ACaption: string; ATop: Integer;
  ABold: Boolean; ASize: Integer): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := Self;
  Result.Left := 12;
  Result.Top := ATop;
  Result.Caption := ACaption;
  if ABold then Result.Font.Style := [fsBold];
  if ASize > 0 then Result.Font.Size := ASize;
end;

procedure TForm1.MakeDivider(ATop: Integer);
var
  B: TBevel;
begin
  B := TBevel.Create(Self);
  B.Parent := Self;
  B.Shape := bsTopLine;
  B.SetBounds(12, ATop, ClientWidth - 24, 2);
end;

function TForm1.MakeButton(const ACaption: string; ALeft, ATop,
  AWidth: Integer; AClick: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(ALeft, ATop, AWidth, 30);
  Result.Caption := ACaption;
  Result.OnClick := AClick;
end;

constructor TForm1.Create(TheOwner: TComponent);
begin
  // Keine .lfm: Form ohne Resource erzeugen und UI im Code aufbauen
  inherited CreateNew(TheOwner);
  BuildUI;
end;

procedure TForm1.BuildUI;
var
  Y: Integer;
  L: TLabel;
begin
  Caption := 'Caffenol Calculator';
  ClientWidth := 450;
  BorderStyle := bsSingle;
  Position := poScreenCenter;

  Y := 12;
  MakeLabel('Caffenol-Rezept wählen:', Y, True);
  Inc(Y, 22);

  cbRezept := TComboBox.Create(Self);
  cbRezept.Parent := Self;
  cbRezept.Style := csDropDownList;
  cbRezept.SetBounds(12, Y, ClientWidth - 24, 28);
  cbRezept.Items.AddStrings(REZEPTE);
  cbRezept.ItemIndex := 0;
  cbRezept.OnChange := @RezeptChanged;
  Inc(Y, 38);

  // Push/Pull (nur C-H)
  lblPP := MakeLabel('Push/Pull (nur Caffenol-C-H):', Y, True);
  spPP := TSpinEdit.Create(Self);
  spPP.Parent := Self;
  spPP.SetBounds(12, Y + 22, 90, 28);
  spPP.MinValue := -3;
  spPP.MaxValue := 3;
  spPP.Value := 0;
  spPP.OnChange := @PushPullChanged;
  Inc(Y, 58);

  MakeDivider(Y);
  Inc(Y, 10);

  MakeLabel('Entwicklungsflüssigkeit:', Y + 5, True);
  edMl := TEdit.Create(Self);
  edMl.Parent := Self;
  edMl.SetBounds(200, Y, 120, 28);
  edMl.TextHint := 'z.B. 500';
  edMl.OnChange := @MlChanged;
  MakeLabel('ml', Y + 5, False).Left := 328;
  Inc(Y, 40);

  MakeDivider(Y);
  Inc(Y, 10);

  MakeLabel('Benötigte Zutaten:', Y, True);
  Inc(Y, 24);
  lblSoda := MakeLabel('', Y, False, 11);    Inc(Y, 22);
  lblVitC := MakeLabel('', Y, False, 11);    Inc(Y, 22);
  lblSalz := MakeLabel('', Y, False, 11);    Inc(Y, 22);
  lblKaffee := MakeLabel('', Y, False, 11);  Inc(Y, 30);

  MakeDivider(Y);
  Inc(Y, 10);

  L := MakeLabel('Anleitung & Hinweise:', Y, True);
  L.Font.Color := clGrayText;
  Inc(Y, 20);
  lblInfo := MakeLabel('', Y, False, 8);
  lblInfo.Font.Color := clGrayText;
  lblInfo.AutoSize := False;
  lblInfo.WordWrap := True;
  lblInfo.SetBounds(12, Y, ClientWidth - 24, 90);
  Inc(Y, 98);

  MakeDivider(Y);
  Inc(Y, 10);

  MakeLabel('Timer & Kipp-Alarme', Y, True);
  Inc(Y, 24);

  lblRest := MakeLabel('', Y, True, 30);
  Inc(Y, 56);

  btnMinus := MakeButton('-', 12, Y, 50, @MinusClick);
  btnPlus := MakeButton('+', 70, Y, 50, @PlusClick);
  Inc(Y, 42);

  btnStart := MakeButton('Start', 12, Y, 90, @StartStopClick);
  btnRecalc := MakeButton('Neu berechnen', 110, Y, 130, @RecalcClick);
  Inc(Y, 40);

  lblNext := MakeLabel('', Y, False, 8);
  lblNext.Font.Color := clGrayText;
  Inc(Y, 20);
  lblStatus := MakeLabel('', Y, True, 11);
  Inc(Y, 26);
  L := MakeLabel('Caffenol Calculator von Uwe Schürmann', Y, False, 8);
  L.Font.Color := clGrayText;
  Inc(Y, 26);

  MakeDivider(Y);
  Inc(Y, 10);

  btnQuit := MakeButton('Beenden', ClientWidth - 112, Y, 100, @QuitClick);
  Inc(Y, 42);

  ClientHeight := Y;

  tmr := TTimer.Create(Self);
  tmr.Enabled := False;
  tmr.Interval := 500;
  tmr.OnTimer := @TimerTick;

  tmrBeep := TTimer.Create(Self);
  tmrBeep.Enabled := False;
  tmrBeep.Interval := 500;
  tmrBeep.OnTimer := @BeepTimerTick;

  RezeptChanged(nil);
end;

{ ---------- Berechnungen ---------- }

function TForm1.RezeptIdx: Integer;
begin
  Result := cbRezept.ItemIndex;
  if Result < 0 then Result := 0;
end;

function TForm1.BasisWert: Double;
var
  fs: TFormatSettings;
  s: string;
begin
  fs := DefaultFormatSettings;
  fs.DecimalSeparator := '.';
  s := StringReplace(Trim(edMl.Text), ',', '.', [rfReplaceAll]);
  Result := StrToFloatDef(s, 0.0, fs);
end;

function TForm1.ZeitFaktor(AStufe: Integer): Double;
begin
  case AStufe of
    -3: Result := 0.40;
    -2: Result := 0.55;
    -1: Result := 0.75;
     0: Result := 1.00;
     1: Result := 1.40;
     2: Result := 1.90;
     3: Result := 2.50;
  else
    Result := 1.00;
  end;
end;

function TForm1.StufenBeschreibung(AStufe: Integer): string;
begin
  if AStufe = 0 then
    Result := 'Normal (0 Stufen)'
  else if AStufe > 0 then
    Result := Format('Push +%d Stufe(n)', [AStufe])
  else
    Result := Format('Pull %d Stufe(n)', [AStufe]);
end;

function TForm1.EntwicklungsZeitSekunden: Integer;
begin
  case RezeptIdx of
    0: Result := 70 * 60;
    1: Result := 13 * 60;
  else
    // Caffenol-C-H: Basiszeit 12 Min., skaliert um Push/Pull
    Result := Round(12 * 60 * ZeitFaktor(spPP.Value));
  end;
end;

function TForm1.BuildEvents(ATotal: Integer): TKippEvents;
var
  t: Integer;
begin
  Result := nil;
  if RezeptIdx = 0 then
  begin
    AddEv(Result, 60);
    t := 20 * 60;
    while t <= 60 * 60 do
    begin
      if t <= ATotal then AddEv(Result, t);
      Inc(t, 20 * 60);
    end;
  end
  else
  begin
    t := 60;
    while t <= ATotal do
    begin
      AddEv(Result, t);
      Inc(t, 60);
    end;
  end;
end;

function TForm1.FormatZeit(ASek: Integer): string;
begin
  Result := Format('%.2d:%.2d', [ASek div 60, ASek mod 60]);
end;

procedure TForm1.UpdateZutaten;
var
  b, soda, vitc, salz, kaffee: Double;
  info, zeitText: string;
  m, s: Integer;
begin
  b := BasisWert;
  case RezeptIdx of
    0:
    begin
      soda := b * 16 / 1000; vitc := b * 10 / 1000;
      salz := b * 15 / 1000; kaffee := b * 40 / 1000;
      info := 'Zeit: 70 Minuten bei ca. 20 °C' + LineEnding +
              'Kipprhythmus: 60 Sek. initial, danach alle 20 Min. 3x kippen' + LineEnding +
              'Empfohlen ab ISO 400 (Standentwicklung)';
    end;
    1:
    begin
      soda := b * 40 / 1000; vitc := b * 16 / 1000;
      salz := 0.0;           kaffee := b * 40 / 1000;
      info := 'Zeit: ca. 12 bis 15 Minuten bei 20 °C' + LineEnding +
              'Kipprhythmus: Erste Minute durchgehend, dann jede Minute 3x kippen' + LineEnding +
              'Empfohlen für mittlere ISO-Filme (z.B. ISO 100/400)';
    end;
  else
    soda := b * 54 / 1000; vitc := b * 16 / 1000;
    salz := b * 15 / 1000; kaffee := b * 40 / 1000;
    m := EntwicklungsZeitSekunden div 60;
    s := EntwicklungsZeitSekunden mod 60;
    if s > 0 then
      zeitText := Format('%d Min. %d Sek.', [m, s])
    else
      zeitText := Format('%d Minuten', [m]);
    info := Format('Zeit: ca. %s bei 20 °C (%s)', [zeitText, StufenBeschreibung(spPP.Value)]) + LineEnding +
            'Kipprhythmus: Erste Minute durchgehend, dann jede Minute 3x kippen' + LineEnding +
            'Empfohlen für hochempfindliche Filme oder Push-Entwicklung';
    if spPP.Value <> 0 then
      info := info + LineEnding +
        'Hinweis: Chemie-Mengen bleiben bei Push/Pull unverändert, nur die Zeit wird angepasst. ' +
        'Faktoren sind Näherungswerte - bei starkem Push (+2/+3) mit Testfilm prüfen.';
  end;

  lblSoda.Caption := 'Waschsoda: ' + FormatFloat('0.00', soda) + ' g';
  lblVitC.Caption := 'Vitamin C: ' + FormatFloat('0.00', vitc) + ' g';
  lblSalz.Caption := 'Salz (od. KBr): ' + FormatFloat('0.00', salz) + ' g';
  lblSalz.Visible := salz > 0;
  lblKaffee.Caption := 'Instant Kaffee: ' + FormatFloat('0.00', kaffee) + ' g';
  lblInfo.Caption := info;
end;

procedure TForm1.UpdateDisplay;
begin
  lblRest.Caption := 'Restzeit: ' + FormatZeit(FRest);

  if Length(FEvents) = 0 then
    lblNext.Caption := 'Keine Kipp-Events für dieses Rezept berechnet.'
  else if FIdx < Length(FEvents) then
    lblNext.Caption := 'Nächster Kippzeitpunkt: ' + FormatZeit(Max(0, FEvents[FIdx]))
  else
    lblNext.Caption := 'Keine weiteren Kipp-Events.';
end;

procedure TForm1.SetRezeptZeitVorgabe;
begin
  FGesamt := Max(0, EntwicklungsZeitSekunden);
  FRest := FGesamt;
  FEvents := BuildEvents(FGesamt);
  FIdx := 0;
  FStartDate := 0;
  UpdateDisplay;
end;

{ ---------- Timer-Logik ---------- }

function TForm1.CurrentElapsed: Integer;
begin
  if FRunning and (FStartDate > 0) then
    Result := Max(0, Trunc((Now - FStartDate) * 86400))
  else
    Result := Max(0, FGesamt - FRest);
end;

procedure TForm1.SyncKippIndex;
var
  el: Integer;
begin
  el := CurrentElapsed;
  FIdx := 0;
  while (FIdx < Length(FEvents)) and (el >= FEvents[FIdx]) do
    Inc(FIdx);
end;

procedure TForm1.ExtendRest(ADelta: Integer);
var
  el: Integer;
begin
  if ADelta <= 0 then Exit;
  el := CurrentElapsed;
  FGesamt := Max(0, FGesamt + ADelta);
  FRest := Max(0, FGesamt - el);
  FEvents := BuildEvents(FGesamt);
  SyncKippIndex;
  UpdateDisplay;
end;

procedure TForm1.VerkuerzeRest(ADelta: Integer);
var
  el: Integer;
begin
  if ADelta <= 0 then Exit;
  el := CurrentElapsed;
  FGesamt := Max(el, FGesamt - ADelta);
  FRest := Max(0, FGesamt - el);
  FEvents := BuildEvents(FGesamt);
  SyncKippIndex;
  UpdateDisplay;
  if (FRest <= 0) and FRunning then
    Stoppe(True);
end;

procedure TForm1.Starte;
begin
  FRunning := True;
  FIdx := 0;
  FRest := FGesamt;
  FEvents := BuildEvents(FGesamt);
  FStartDate := Now;
  lblStatus.Caption := '';
  btnStart.Caption := 'Stop';
  tmr.Enabled := True;
  UpdateDisplay;
end;

procedure TForm1.Stoppe(AFertig: Boolean);
begin
  FRunning := False;
  tmr.Enabled := False;
  FStartDate := 0;
  btnStart.Caption := 'Start';
  if AFertig then
    NotifyFertig
  else
  begin
    lblStatus.Caption := '';
    tmrBeep.Enabled := False;
  end;
  UpdateDisplay;
end;

procedure TForm1.TimerTick(Sender: TObject);
var
  el, verbleibend: Integer;
begin
  if (not FRunning) or (FStartDate = 0) then Exit;

  el := Trunc((Now - FStartDate) * 86400);
  verbleibend := FGesamt - el;
  FRest := Max(0, verbleibend);

  while (FIdx < Length(FEvents)) and (el >= FEvents[FIdx]) do
  begin
    NotifyKippen;
    Inc(FIdx);
  end;

  UpdateDisplay;

  if verbleibend <= 0 then
    Stoppe(True);
end;

{ ---------- Ton ---------- }

function FindAlarmFile: string;
var
  dirs: array[0..2] of string;
  names: array[0..1] of string;
  i, j: Integer;
begin
  Result := '';
  dirs[0] := ExtractFilePath(ParamStr(0));
  dirs[1] := IncludeTrailingPathDelimiter(GetCurrentDir);
  dirs[2] := ExtractFilePath(ParamStr(0)) + '../Resources/';
  names[0] := 'alarm.mp3';
  names[1] := 'alarm.wav';
  for i := 0 to High(dirs) do
    for j := 0 to High(names) do
      if FileExists(dirs[i] + names[j]) then
        Exit(ExpandFileName(dirs[i] + names[j]));
end;

{$IFNDEF WINDOWS}
function TryPlayer(const AExe: string; const AArgs: array of string;
  const AFile: string): Boolean;
var
  P: TProcess;
  Exe: string;
  i: Integer;
begin
  Result := False;
  Exe := FindDefaultExecutablePath(AExe);
  if Exe = '' then Exit;
  P := TProcess.Create(nil);
  try
    try
      P.Executable := Exe;
      for i := 0 to High(AArgs) do
        P.Parameters.Add(AArgs[i]);
      P.Parameters.Add(AFile);
      P.Options := [poNoConsole];
      P.Execute;
      Result := True;
    except
      Result := False;
    end;
  finally
    P.Free;
  end;
end;
{$ENDIF}

procedure TForm1.WarnSound(const AMsg: string);
begin
  if FWarned then Exit;
  FWarned := True;
  ShowMessage(AMsg);
end;

procedure TForm1.PlayAlarm;
var
  f: string;
  {$IFDEF WINDOWS}
  cmd: string;
  {$ENDIF}
begin
  f := FindAlarmFile;
  if f = '' then
  begin
    WarnSound('alarm.mp3 (oder alarm.wav) wurde nicht gefunden.' + LineEnding +
      'Bitte die Datei hier ablegen:' + LineEnding +
      ExtractFilePath(ParamStr(0)));
    SysUtils.Beep;
    Exit;
  end;

  {$IFDEF WINDOWS}
  mciSendStringA('close alarm', nil, 0, 0);
  if LowerCase(ExtractFileExt(f)) = '.mp3' then
    cmd := 'open "' + f + '" type mpegvideo alias alarm'
  else
    cmd := 'open "' + f + '" alias alarm';
  mciSendStringA(PAnsiChar(AnsiString(cmd)), nil, 0, 0);
  mciSendStringA('play alarm', nil, 0, 0);
  {$ELSE}
  {$IFDEF DARWIN}
  if TryPlayer('afplay', [], f) then Exit;
  {$ELSE}
  if TryPlayer('ffplay', ['-nodisp', '-autoexit', '-loglevel', 'quiet'], f) then Exit;
  if TryPlayer('mpv', ['--no-video', '--really-quiet'], f) then Exit;
  if TryPlayer('mpg123', ['-q'], f) then Exit;
  if TryPlayer('cvlc', ['--play-and-exit', '--quiet'], f) then Exit;
  if TryPlayer('play', ['-q'], f) then Exit;
  if TryPlayer('paplay', [], f) then Exit;
  if TryPlayer('aplay', ['-q'], f) then Exit;
  {$ENDIF}
  WarnSound('Es wurde kein Audio-Player gefunden.' + LineEnding +
    'Unter Linux bitte einen installieren, z.B.:' + LineEnding +
    'sudo apt install mpg123');
  SysUtils.Beep;
  {$ENDIF}
end;

procedure TForm1.BeepTimes(ACount: Integer);
begin
  if ACount <= 0 then Exit;
  PlayAlarm;
  FBeepsLeft := ACount - 1;
  tmrBeep.Enabled := FBeepsLeft > 0;
end;

procedure TForm1.BeepTimerTick(Sender: TObject);
begin
  if FBeepsLeft > 0 then
  begin
    PlayAlarm;
    Dec(FBeepsLeft);
  end;
  if FBeepsLeft <= 0 then
    tmrBeep.Enabled := False;
end;

procedure TForm1.NotifyKippen;
begin
  lblStatus.Font.Color := clRed;
  lblStatus.Caption := 'Jetzt kippen (gemäß Rezept)!';
  BeepTimes(1);
end;

procedure TForm1.NotifyFertig;
begin
  lblStatus.Font.Color := clGreen;
  lblStatus.Caption := 'Entwicklung fertig.';
  BeepTimes(2);
end;

{ ---------- Event-Handler ---------- }

procedure TForm1.RezeptChanged(Sender: TObject);
begin
  spPP.Value := 0;
  Stoppe(False);
  lblPP.Visible := RezeptIdx = 2;
  spPP.Visible := RezeptIdx = 2;
  SetRezeptZeitVorgabe;
  UpdateZutaten;
end;

procedure TForm1.PushPullChanged(Sender: TObject);
begin
  Stoppe(False);
  SetRezeptZeitVorgabe;
  UpdateZutaten;
end;

procedure TForm1.MlChanged(Sender: TObject);
begin
  UpdateZutaten;
end;

procedure TForm1.MinusClick(Sender: TObject);
begin
  if FRunning then
    VerkuerzeRest(60)
  else
  begin
    FGesamt := Max(0, FGesamt - 60);
    FRest := FGesamt;
    FEvents := BuildEvents(FGesamt);
    FIdx := 0;
    UpdateDisplay;
  end;
end;

procedure TForm1.PlusClick(Sender: TObject);
begin
  if FRunning then
    ExtendRest(60)
  else
  begin
    Inc(FGesamt, 60);
    FRest := FGesamt;
    FEvents := BuildEvents(FGesamt);
    FIdx := 0;
    UpdateDisplay;
  end;
end;

procedure TForm1.StartStopClick(Sender: TObject);
begin
  if FRunning then
    Stoppe(False)
  else
    Starte;
end;

procedure TForm1.RecalcClick(Sender: TObject);
begin
  Stoppe(False);
  SetRezeptZeitVorgabe;
  UpdateZutaten;
end;

procedure TForm1.QuitClick(Sender: TObject);
begin
  Close;
end;

end.
