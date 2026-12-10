(* Scoped string bindings for the current fibre or thread root. Each live context
   owns one layer. Records retain a read-only snapshot of the visible values. *)
unit Slog.Context;

interface

uses Generics.Collections;

type
  TLogContextSnapshot = class
  private
    FValues: TDictionary<string, string>;
    function GetValue(Name: string): string;
  public
    function TryGetValue(const Name: string; var Value: string): Boolean;
    property Items[Name: string]: string read GetValue; default;
  end;

  TLogContext = class
  protected
    function GetValue(Name: string): string; virtual; abstract;
    procedure SetValue(Name, Value: string); virtual; abstract;
  public
    property Items[Name: string]: string read GetValue write SetValue; default;
  end;

function NewLogContext(): TLogContext;
function CaptureLogContext(): TLogContextSnapshot;

implementation

uses Classes;

type
  TContextMap = TDictionary<string, string>;

  TContextStore = class
    Lock: TCriticalSection;
    Layers: TList<TContextMap>;
    Cached: TLogContextSnapshot;
    constructor Create();
    function Snapshot(): TLogContextSnapshot;
  end;

  TScopedContext = class(TLogContext)
  private
    FStore: TContextStore;
    FLayer: TContextMap;
  protected
    function GetValue(Name: string): string; override;
    procedure SetValue(Name, Value: string); override;
  public
    constructor Create(Store: TContextStore);
    destructor Destroy; override;
  end;

threadvar
  ThreadStore: TContextStore;

var
  EmptySnapshot: TLogContextSnapshot;

function TLogContextSnapshot.TryGetValue(const Name: string; var Value: string): Boolean;
begin
  Value := '';
  Result := (FValues <> nil) and FValues.TryGetValue(Name, Value);
end;

function TLogContextSnapshot.GetValue(Name: string): string;
begin
  TryGetValue(Name, Result);
end;

constructor TContextStore.Create();
begin
  Lock := TCriticalSection.Create();
  Layers := TList<TContextMap>.Create();
end;

function TContextStore.Snapshot(): TLogContextSnapshot;
var
  I: Int;
  Layer: TContextMap;
  Name: string;
  Built: TLogContextSnapshot;
begin
  Lock.Enter();
  try
    if Cached = nil then
    begin
      Built := EmptySnapshot;
      for I := 0 to Layers.Count - 1 do
      begin
        Layer := Layers[I];
        for Name in Layer.Keys() do
        begin
          if Built = EmptySnapshot then
          begin
            Built := TLogContextSnapshot.Create();
            Built.FValues := TContextMap.Create();
          end;
          Built.FValues.Add(Name, Layer[Name]);
        end;
      end;
      Cached := Built;
    end;
    Result := Cached;
  finally
    Lock.Leave();
  end;
end;

constructor TScopedContext.Create(Store: TContextStore);
begin
  FLayer := TContextMap.Create();
  FStore := Store;
  FStore.Lock.Enter();
  try
    FStore.Layers.Add(FLayer);
  finally
    FStore.Lock.Leave();
  end;
end;

destructor TScopedContext.Destroy;
var
  Index: Int;
begin
  if FStore <> nil then
  begin
    FStore.Lock.Enter();
    try
      Index := FStore.Layers.IndexOf(FLayer);
      if Index >= 0 then
      begin
        FStore.Layers.Delete(Index);
        FStore.Cached := nil;
      end;
    finally
      FStore.Lock.Leave();
    end;
  end;
  inherited Destroy();
end;

function TScopedContext.GetValue(Name: string): string;
begin
  Result := FStore.Snapshot().GetValue(Name);
end;

procedure TScopedContext.SetValue(Name, Value: string);
begin
  FStore.Lock.Enter();
  try
    FLayer.Add(Name, Value);
    FStore.Cached := nil;
  finally
    FStore.Lock.Leave();
  end;
end;

function NewLogContext(): TLogContext;
begin
  if ThreadStore = nil then
    ThreadStore := TContextStore.Create();
  Result := TScopedContext.Create(ThreadStore);
end;

function CaptureLogContext(): TLogContextSnapshot;
begin
  if ThreadStore = nil then
    Result := EmptySnapshot
  else
    Result := ThreadStore.Snapshot();
end;

initialization
  EmptySnapshot := TLogContextSnapshot.Create();
end.
