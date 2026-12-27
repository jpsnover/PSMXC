namespace Microsoft.PowerShell.Mxc.Container;

/// <summary>
/// The objects commands wrote last, so that a copy the host passes back can be exchanged for the original. An object's
/// id is how many the server had written by then; the host counts what it receives, so no object has to carry one.
/// The least recently used go first, and the host's copy is used in place of one that has gone.
/// </summary>
internal sealed class KeptObjects
{
    internal const int Size = 10000;

    private readonly Dictionary<long, LinkedListNode<(long Id, object Value)>> _byId = new();
    private readonly LinkedList<(long Id, object Value)> _byUse = new();

    /// <summary>How many objects have been written.</summary>
    internal long Written { get; private set; }

    /// <param name="value">Null for a value that is as good as its copy.</param>
    internal void Add(object? value)
    {
        Written++;
        if (value is null) return;
        _byId[Written] = _byUse.AddLast((Written, value));
        if (_byUse.Count <= Size) return;
        _byId.Remove(_byUse.First!.Value.Id);
        _byUse.RemoveFirst();
    }

    internal object? Find(long id)
    {
        if (!_byId.TryGetValue(id, out var node)) return null;
        _byUse.Remove(node);
        _byUse.AddLast(node);
        return node.Value.Value;
    }
}
