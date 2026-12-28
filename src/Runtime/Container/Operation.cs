using System.Management.Automation;
using Microsoft.PowerShell.Mxc.Wire;

namespace Microsoft.PowerShell.Mxc.Container;

/// <summary>One pipeline or question from the host, and how far it has got.</summary>
internal sealed class Operation
{
    internal Operation(Message request) { Request = request; Credit = Framing.Window; ExpectsInput = request.Flag("in"); MarksInput = request.Flag("mark"); }

    internal Message Request { get; }
    internal int Id => Request.Id;
    internal bool IsQuery => Request.Kind == "query";
    internal bool ExpectsInput { get; }
    /// <summary>The host wants to know when each input is done with.</summary>
    internal bool MarksInput { get; }
    internal SteppablePipeline?[] Stages { get; set; } = Array.Empty<SteppablePipeline?>();
    internal bool[] StageBegun { get; set; } = Array.Empty<bool>();
    /// <summary>A stage's own command wrote an error, so $? is false.</summary>
    internal bool Failed { get; set; }
    internal Queue<object?> Input { get; } = new();
    internal bool InputDone { get; set; }
    internal bool Begun { get; set; }
    /// <summary>A step of it is on the stack, perhaps under steps of others.</summary>
    internal bool Busy { get; set; }
    internal volatile bool Stopping;
    /// <summary>Records it may still send before the host has to read.</summary>
    internal int Credit { get; set; }
    internal bool AskedForCredit { get; set; }
    /// <summary>It has asked whether the host has room for more bytes, and has to wait for the answer.</summary>
    internal bool AwaitingRoom { get; set; }
    /// <summary>The host answered that it has none until its caller has read.</summary>
    internal bool NoRoom { get; set; }
    /// <summary>What <see cref="Server"/> had spent on writing when the host last had room.</summary>
    internal long RoomAt { get; set; }
    /// <summary>The stage whose code is running; -1 before the first.</summary>
    internal int Stage { get; set; } = -1;
    /// <summary>Stages up to this one are over because a later command wanted no more input.</summary>
    internal int EndedThrough { get; set; } = -1;
    internal Exception? Failure { get; set; }
    internal int FailedStage { get; set; } = -1;
    /// <summary>$LASTEXITCODE as it left it.</summary>
    internal object? LastExitCode { get; set; }

    internal bool Runnable => !Busy && (!Begun || Stopping || Input.Count > 0 || InputDone);

    internal void DisposeStages()
    {
        foreach (var stage in Stages)
        {
            if (stage is null) continue;
            try { stage.Clean(); }
            catch (Exception) { /* How the command ended is decided by now, and one clean block must not keep the others from running. */ }
            stage.Dispose();
        }
        Stages = Array.Empty<SteppablePipeline?>();
    }
}
