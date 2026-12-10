(* Public logging interface and process-wide provider registration. At checks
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
    function CreateHandle(Level: TLogLevel; const ScopeName: string): TLogging;
  protected
    function IsEnabled(Level: TLogLevel): Boolean; virtual; abstract;
    function IsEnabledFor(Level: TLogLevel; const ScopeName: string): Boolean; virtual;
    procedure Emit(const Entry: TLogRecord); virtual; abstract;
  public
    function Context(): TLogContext;
    function At(Level: TLogLevel): TLogging; overload;
    function At(Level: TLogLevel; const ScopeName: string): TLogging; overload;
  end;

  TLogging = class
  private
    FLogger: TLogger;
    FLevel: TLogLevel;
    FScopeName: string;
    FExitMessage: TLogMessage;
    procedure WriteRecord(Kind: TLogKind; const Text: string; Cause: Exception);
    constructor Create(ALogger: TLogger; Level: TLogLevel);
  public
    procedure Log(Message: TLogMessage); overload;
    procedure Log(Cause: Exception; Message: TLogMessage); overload;
    procedure Log(const Fmt: string; const Args: array of const); overload;
    procedure Log(Cause: Exception; const Fmt: string; const Args: array of const); overload;
    procedure Enter(Message: TLogMessage); overload;
    procedure Enter(Cause: Exception; Message: TLogMessage); overload;
    procedure OnExit(Message: TLogMessage);
    destructor Destroy; override;
  end;

  TLogProvider = function(): TLogger;

function RegisterDefaultLogProvider(const Name: string; Provider: TLogProvider): Boolean;
function DefaultLogger(): TLogger;

implementation

uses Classes;

var
  Disabled: TLogging;
  ProviderLock: TCriticalSection;
  ProviderName: string;
  RegisteredLogger: TLogger;

function RegisterDefaultLogProvider(const Name: string; Provider: TLogProvider): Boolean;
var Logger: TLogger;
begin
  if (Name = '') or not Assigned(Provider) then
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
    Logger := Provider();
    if Logger = nil then raise Exception.Create('Log provider returned no logger: ' + Name);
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
    RegisteredLogger := Logger;
  finally
    ProviderLock.Leave();
  end;
  Result := True;
end;

function DefaultLogger(): TLogger;
begin
  ProviderLock.Enter();
  try
    Result := RegisteredLogger;
  finally
    ProviderLock.Leave();
  end;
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

function TLogger.CreateHandle(Level: TLogLevel; const ScopeName: string): TLogging;
begin
  if IsEnabledFor(Level, ScopeName) then
  begin
    Result := TLogging.Create(Self, Level);
    Result.FScopeName := ScopeName;
  end
  else
    Result := Disabled;
end;

function TLogger.At(Level: TLogLevel): TLogging;
begin
  Result := CreateHandle(Level, '');
end;

function TLogger.At(Level: TLogLevel; const ScopeName: string): TLogging;
begin
  Result := CreateHandle(Level, ScopeName);
  if Result.FLogger <> nil then
    Result.WriteRecord(lkEnter, ScopeName, nil);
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
  Entry.ScopeName := FScopeName;
  Entry.Context := CaptureLogContext();
  FLogger.Emit(Entry);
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
