using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc.Container;

/// <summary>
/// The one command the host runs here. It lives as long as the session: its input carries the host's messages, its
/// output and error streams carry the module's records. Stopping it stops what the module is doing, not the module.
/// </summary>
[Cmdlet(VerbsLifecycle.Start, "MxcServer")]
public sealed class StartMxcServerCommand : PSCmdlet
{
    [Parameter(Mandatory = true)] public string Token { get; set; } = "";
    [Parameter(Mandatory = true)] public PSLanguageMode LanguageMode { get; set; }
    [Parameter(Mandatory = true)] public PSLanguageMode EndpointLanguageMode { get; set; }
    [Parameter(ValueFromPipeline = true)] public PSObject? InputObject { get; set; }

    private Server? _server;

    protected override void BeginProcessing()
    {
        Server.Prepare();
        // From here on the connection takes commands only, whatever the module's own mode is.
        System.Management.Automation.Runspaces.Runspace.DefaultRunspace.SessionStateProxy.LanguageMode = PSLanguageMode.NoLanguage;
        _server = Server.Attach(Token, LanguageMode, EndpointLanguageMode);
        _server.Drain(this);
    }

    protected override void ProcessRecord()
    {
        _server!.Receive(InputObject);
        _server.Drain(this);
    }

    protected override void StopProcessing() => _server?.HardStop();
}

/// <summary>Only its error pipe and "expects no input" matter: a pipeline without input is begun on its behalf.</summary>
[Cmdlet(VerbsCommon.Get, "MxcAnchor")]
public sealed class AnchorCommand : PSCmdlet
{
    [Parameter(Mandatory = true)] public object Server { get; set; } = null!;
    protected override void BeginProcessing() => ((Server)Server).Anchor = this;
}

/// <summary>Runs every invocation of the session on the module's thread.</summary>
[Cmdlet(VerbsLifecycle.Invoke, "MxcLoop")]
public sealed class LoopCommand : PSCmdlet
{
    [Parameter(Mandatory = true)] public object Server { get; set; } = null!;
    [Parameter(ValueFromPipeline = true)] public PSObject? InputObject { get; set; }
    protected override void EndProcessing() => ((Server)Server).Loop(this);
}

/// <summary>The end of each stage: hands its output to the next stage, or to the host.</summary>
[Cmdlet(VerbsCommunications.Send, "MxcOutput")]
public sealed class ForwardCommand : PSCmdlet
{
    internal const string Name = "Send-MxcOutput";
    [Parameter(Mandatory = true)] public object Target { get; set; } = null!;
    [Parameter(ValueFromPipeline = true)] [AllowNull] public PSObject? InputObject { get; set; }
    protected override void ProcessRecord() => ((Action<PSObject?>)Target)(InputObject);
}

/// <summary>Runs a piece of the server's work as a pipeline of its own, which then knows whether a stage failed.</summary>
[Cmdlet(VerbsLifecycle.Invoke, "MxcPart")]
public sealed class PartCommand : PSCmdlet
{
    internal const string Name = "Invoke-MxcPart";
    [Parameter] public object? Part { get; set; }
    protected override void EndProcessing() => (Part as Action ?? Server.TakeNext())?.Invoke();
}
