using System.Globalization;
using System.Management.Automation;
using System.Management.Automation.Internal;
using System.Management.Automation.Remoting.Client;
using System.Management.Automation.Runspaces;

namespace Microsoft.PowerShell.Mxc;

/// <summary>Connects a PowerShell runspace to a server-mode pwsh inside an MXC container, over its standard pipes.</summary>
public sealed class MxcConnectionInfo : RunspaceConnectionInfo
{
    private readonly Runtime.MxcServerProcess _server;

    /// <summary>The container starts when the runspace opens. Process.CommandLine must be a pwsh server-mode command line.</summary>
    public MxcConnectionInfo(MxcLaunchRequest request)
        : this(new Runtime.MxcServerProcess(request ?? throw new ArgumentNullException(nameof(request)))) { }

    internal MxcConnectionInfo(Runtime.MxcServerProcess server)
    {
        _server = server;
        Culture = CultureInfo.CurrentCulture;
        UICulture = CultureInfo.CurrentUICulture;
    }

    public MxcPolicy Policy => _server.Request.Policy;

    public override string ComputerName { get => $"MXC {Policy}"; set => throw new NotSupportedException(); }
    public override PSCredential? Credential { get => null; set => throw new NotSupportedException(); }
    public override AuthenticationMechanism AuthenticationMechanism
    {
        get => AuthenticationMechanism.Default;
        set { if (value != AuthenticationMechanism.Default) throw new NotSupportedException(); }
    }
    public override string CertificateThumbprint { get => ""; set => throw new NotSupportedException(); }

    // The engine clones the info it is given; every copy means the same container.
    public override RunspaceConnectionInfo Clone() => new MxcConnectionInfo(_server) { Culture = Culture, UICulture = UICulture };

    public override BaseClientSessionTransportManager CreateClientSessionTransportManager(Guid instanceId, string sessionName, PSRemotingCryptoHelper cryptoHelper) =>
        new Runtime.MxcClientTransport(_server, instanceId, cryptoHelper);
}
