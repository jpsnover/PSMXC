using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc.Container;

// The engine makes a command's scope a child of the scope that is current when the command is built, and cuts that link
// when the command that owned it ends. So a command that began while another was paused inside a function would see that
// function's variables, and find no command and no variable of its module once the other one was over.
internal sealed partial class Server
{
    /// <summary>
    /// The global scope, or a module's own. A pipeline that was dot-sourced there while nothing else ran brings the
    /// scope back for as long as one of its steps takes. A step cannot be entered twice, so there is always a spare one.
    /// </summary>
    private sealed class Place
    {
        internal PSModuleInfo? Module;
        internal readonly Stack<SteppablePipeline> Free = new();
    }

    // Innermost first. The global scope comes last on the stack, because commands are looked up from there.
    private readonly List<Place> _places = new();
    private ScriptBlock? _step;
    private static ScriptBlock s_dotHere = null!, s_dotThere = null!;

    /// <summary>
    /// Made in the full language, because the engine does not look at variables when a constrained block becomes a
    /// pipeline. Their text is fixed and gets nothing from a module; what they start runs in the module's own language mode.
    /// </summary>
    internal static void Prepare()
    {
        s_dotHere ??= ScriptBlock.Create("param($b) . $b");
        s_dotThere ??= ScriptBlock.Create("param($m, $b) . $m $b");
    }

    private SteppablePipeline Open(Place place)
    {
        // Dot-sourced code must leave nothing in the module's scope, not even $_ or $args, which a command that has none
        // of its own would find there. So the block has no parameters and gets no input that means anything.
        _step ??= ScriptBlock.Create($"process {{ {PartCommand.Name} }}");
        var pipeline = place.Module is null
            ? s_dotHere.GetSteppablePipeline(CommandOrigin.Internal, new object[] { _step })
            : s_dotThere.GetSteppablePipeline(CommandOrigin.Internal, new object[] { place.Module, _step });
        pipeline.Begin(expectInput: true);
        return pipeline;
    }

    /// <summary>After an import, or a removal. A module that was not there before cannot have anything paused in it.</summary>
    private void FindPlaces()
    {
        if (_places.Count == 0) Add(null);
        var modules = RunCommand("Get-Module", ("All", true)).Select(static m => m?.BaseObject).OfType<PSModuleInfo>().Where(static m => m.SessionState is not null).ToArray();
        _places.RemoveAll(p => p.Module is not null && !modules.Contains(p.Module));
        foreach (var module in modules) if (!_places.Exists(p => ReferenceEquals(p.Module, module))) Add(module);

        void Add(PSModuleInfo? module)
        {
            var place = new Place { Module = module };
            try { place.Free.Push(Open(place)); }
            catch (RuntimeException) when (module is not null) { return; }     // no script can run in it, so nothing can be paused in it
            _places.Add(place);
        }
    }

    /// <summary>Runs something as if no command were paused below it.</summary>
    private void AtTop(Action run) => Within(_places.ToArray(), _places.Count - 1, run);

    private void Within(Place[] places, int i, Action run)
    {
        if (i < 0) { run(); return; }
        var place = places[i];
        var pipeline = place.Free.Pop();
        System.Runtime.ExceptionServices.ExceptionDispatchInfo? thrown = null;
        Action part = () =>
        {
            try
            {
                if (place.Free.Count == 0) place.Free.Push(Open(place));
                Within(places, i - 1, run);
            }
            catch (Exception e) { thrown = System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(e); }
        };
        _next = part;
        try { pipeline.Process(null); }
        finally { place.Free.Push(pipeline); }
        thrown?.Throw();
    }

    private Action? _next;

    /// <summary>For <see cref="PartCommand"/> without a part. Null when a module calls that command itself.</summary>
    internal static Action? TakeNext()
    {
        var next = s_current!._next;
        s_current._next = null;
        return next;
    }
}
