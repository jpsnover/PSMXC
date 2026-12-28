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

    public override string ComputerName { get => $"MXC {Policy}"; set => throw Fixed(nameof(ComputerName)); }
    public override PSCredential? Credential { get => null; set => throw Fixed(nameof(Credential)); }
    public override AuthenticationMechanism AuthenticationMechanism
    {
        get => AuthenticationMechanism.Default;
        set { if (value != AuthenticationMechanism.Default) throw Fixed(nameof(AuthenticationMechanism)); }
    }
    public override string CertificateThumbprint { get => ""; set => throw Fixed(nameof(CertificateThumbprint)); }

    private NotSupportedException Fixed(string property) => new(
        $"{property} of the connection to the container of MXC policy '{Policy}' cannot be set: the connection is a pipe on this computer, without a login. Leave it out, or make another MxcConnectionInfo for another policy.");

    // The engine clones the info it is given; every copy means the same container.
    public override RunspaceConnectionInfo Clone() => new MxcConnectionInfo(_server) { Culture = Culture, UICulture = UICulture };

    public override BaseClientSessionTransportManager CreateClientSessionTransportManager(Guid instanceId, string sessionName, PSRemotingCryptoHelper cryptoHelper) =>
        new Runtime.MxcClientTransport(_server, instanceId, cryptoHelper);
}
