(* Named loggers, level handles and the process-wide log factory. At checks
   admission once per handle. Enabled handles can emit a leave on final release. *)
unit Slog.Api;

interface

uses DateUtils, SysUtils, Slog.Context;

type
  TLogContext = Slog.Context.TLogContext;
  TLogContextSnapshot = Slog.Context.TLogContextSnapshot;

  TLogLevel = (llTrace, llDebug, llInfo, llWarn, llError);
  TLogKind = (lkMessage, lkEnter, lkLeave);
  TLogMessage = reference to function(): string;

  TLogRecord = record
    Level: TLogLevel;
    Kind: TLogKind;
    Timestamp: TInstant;
    Exception: SysUtils.Exception;
    Text: string;
    ScopeName: string;
    Context: TLogContextSnapshot;
  end;

  TLogging = class;

  TLogger = class
  private
    FName: string;
  protected
    function IsEnabled(Level: TLogLevel): Boolean; virtual; abstract;
    function IsEnabledFor(Level: TLogLevel; const ScopeName: string): Boolean; virtual;
    procedure Emit(const Entry: TLogRecord); virtual; abstract;
  public
    constructor Create(const AName: string);
    property Name: string read FName;
    function Context(): TLogContext;
    function At(Level: TLogLevel): TLogging;
  end;

  TLogging = class
  private
    FLogger: TLogger;
    FLevel: TLogLevel;
    FExitMessage: TLogMessage;
    procedure WriteRecord(Kind: TLogKind; const Text: string; Cause: Exception);
    constructor Create(ALogger: TLogger; Level: TLogLevel);
  public
    procedure Log(const Text: string); overload;
    procedure Log(Cause: Exception; const Text: string); overload;
    procedure Log(Message: TLogMessage); overload;
    procedure Log(Cause: Exception; Message: TLogMessage); overload;
    procedure Log(const Fmt: string; const Args: array of const); overload;
    procedure Log(Cause: Exception; const Fmt: string; const Args: array of const); overload;
    procedure Enter(Message: TLogMessage); overload;
    procedure Enter(Cause: Exception; Message: TLogMessage); overload;
    procedure OnExit(Message: TLogMessage);
    destructor Destroy; override;
  end;

  TLogFactory = class;
  TCreateLogFactory = function(): TLogFactory;

  TLogFactory = class
  public
    static function RegisterProvider(const Name: string; CreateFactory: TCreateLogFactory): Boolean;
    static function Current(): TLogFactory;
    function Logger(const Name: string = ''): TLogger; virtual; abstract;
    procedure Flush(); virtual;
    procedure Shutdown(); virtual;
    function Dropped(const EmitterName: string): Int64; virtual;
  end;

function DefaultLogger(const Name: string = ''): TLogger;

implementation

uses Classes;

var
  Disabled: TLogging;
  ProviderLock: TCriticalSection;
  ProviderName: string;
  RegisteredFactory: TLogFactory;

procedure TLogFactory.Flush();
begin
end;

procedure TLogFactory.Shutdown();
begin
end;

function TLogFactory.Dropped(const EmitterName: string): Int64;
begin
  raise Exception.Create('Expected a reachable async emitter: ' + EmitterName);
end;

static function TLogFactory.RegisterProvider(const Name: string; CreateFactory: TCreateLogFactory): Boolean;
var Factory: TLogFactory;
begin
  if (Name = '') or not Assigned(CreateFactory) then
    raise Exception.Create('Expected a log provider name and function');
  ProviderLock.Enter();
  try
    if ProviderName <> '' then
    begin
      WriteLn(StdErr, 'slog-api: cannot register ', Name,
        ': default log provider ', ProviderName, ' is already registered');
      Exit(False);
    end;
    ProviderName := Name;
  finally
    ProviderLock.Leave();
  end;

  { Reserve the slot before opening sinks. Provider code runs outside the lock. }
  try
    Factory := CreateFactory();
    if Factory = nil then raise Exception.Create('Log provider returned no factory: ' + Name);
  except
    ProviderLock.Enter();
    try
      ProviderName := '';
    finally
      ProviderLock.Leave();
    end;
    raise;
  end;
  ProviderLock.Enter();
  try
    RegisteredFactory := Factory;
  finally
    ProviderLock.Leave();
  end;
  Result := True;
end;

static function TLogFactory.Current(): TLogFactory;
begin
  ProviderLock.Enter();
  try
    Result := RegisteredFactory;
  finally
    ProviderLock.Leave();
  end;
end;

function DefaultLogger(const Name: string): TLogger;
var Factory: TLogFactory;
begin
  Factory := TLogFactory.Current();
  if Factory = nil then Exit(nil);
  Result := Factory.Logger(Name);
end;

constructor TLogging.Create(ALogger: TLogger; Level: TLogLevel);
begin
  FLogger := ALogger;
  FLevel := Level;
end;

function TLogger.Context(): TLogContext;
begin
  Result := NewLogContext();
end;

function TLogger.IsEnabledFor(Level: TLogLevel; const ScopeName: string): Boolean;
begin
  Result := IsEnabled(Level);
end;

constructor TLogger.Create(const AName: string);
begin
  FName := AName;
end;

function TLogger.At(Level: TLogLevel): TLogging;
begin
  if IsEnabledFor(Level, FName) then
    Result := TLogging.Create(Self, Level)
  else
    Result := Disabled;
end;

procedure TLogging.WriteRecord(Kind: TLogKind; const Text: string; Cause: Exception);
var
  Entry: TLogRecord;
begin
  Entry.Level := FLevel;
  Entry.Kind := Kind;
  Entry.Timestamp := InstantNow();
  Entry.Exception := Cause;
  Entry.Text := Text;
  Entry.ScopeName := FLogger.Name;
  Entry.Context := CaptureLogContext();
  FLogger.Emit(Entry);
end;

procedure TLogging.Log(const Text: string);
begin
  Log(nil, Text);
end;

procedure TLogging.Log(Cause: Exception; const Text: string);
begin
  if FLogger <> nil then
    WriteRecord(lkMessage, Text, Cause);
end;

procedure TLogging.Log(Message: TLogMessage);
begin
  Log(nil, Message);
end;

procedure TLogging.Log(Cause: Exception; Message: TLogMessage);
begin
  if FLogger <> nil then
    WriteRecord(lkMessage, Message(), Cause);
end;

procedure TLogging.Log(const Fmt: string; const Args: array of const);
begin
  Log(nil, Fmt, Args);
end;

procedure TLogging.Log(Cause: Exception; const Fmt: string; const Args: array of const);
begin
  if FLogger <> nil then
    WriteRecord(lkMessage, Format(Fmt, Args), Cause);
end;

procedure TLogging.Enter(Message: TLogMessage);
begin
  Log(nil, Message);
end;

procedure TLogging.Enter(Cause: Exception; Message: TLogMessage);
begin
  Log(Cause, Message);
end;

procedure TLogging.OnExit(Message: TLogMessage);
begin
  if FLogger <> nil then
    FExitMessage := Message;
end;

destructor TLogging.Destroy;
begin
  if Assigned(FExitMessage) then
    try
      WriteRecord(lkLeave, FExitMessage(), nil);
    except
      { A failed diagnostic during ARC cleanup must preserve the caller's exception. }
    end;
  inherited Destroy();
end;

initialization
  ProviderLock := TCriticalSection.Create();
  Disabled := TLogging.Create(nil, llTrace);

end.
