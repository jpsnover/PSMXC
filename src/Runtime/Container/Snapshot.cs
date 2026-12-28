using System.Collections;
using System.Management.Automation;

namespace Microsoft.PowerShell.Mxc.Container;

/// <summary>Makes a value safe to serialize on another thread than the module's.</summary>
internal static class Snapshot
{
    /// <summary>True for values that cannot change, so nobody needs to wait for them to be serialized.</summary>
    internal static bool IsConstant(object? value)
    {
        var o = value is PSObject p ? p.BaseObject : value;
        return o is null or string or decimal or DateTime or DateTimeOffset or TimeSpan or Guid or Version or Uri || o.GetType() is { IsPrimitive: true } or { IsEnum: true };
    }

    /// <summary>
    /// Runs the object's script properties now, in the module's runspace. The thread that serializes has another
    /// runspace, and running them there would wait for this one.
    /// </summary>
    /// <param name="undo">Run these, last one first, when the result has been serialized. Until then a live object may
    /// carry values in place of its own members.</param>
    /// <param name="added">Properties to add to what is sent.</param>
    internal static PSObject Of(PSObject value, Stack<Action> undo, List<(string Name, object? Value)>? added = null)
    {
        if (added is null && IsConstant(value)) return value;
        if (IsTooDeep(value, MaxDepth)) throw new PSInvalidOperationException($"An object that a contained command wrote ({value.BaseObject.GetType().Name}) was not sent to the host: it has collections more than {MaxDepth} levels deep. Write its parts one by one, or turn it into text with ConvertTo-Json.");
        List<(string Name, object? Value)>? computed = added;
        var contradictory = false;
        foreach (var property in value.Properties)
        {
            if (property is PSAliasProperty alias) contradictory |= value.Properties[alias.ReferencedMemberName] is null;
            if (property is not PSScriptProperty) continue;
            object? result;
            try { result = property.Value; }
            catch (Exception e) when (e is not PipelineStoppedException) { result = null; }     // as PowerShell shows a property that fails
            (computed ??= new()).Add((property.Name, result));
        }
        if (contradictory) return Plain(value, computed);
        if (computed is null) return value;

        var own = Own(value).ToArray();
        var copy = value.Copy();
        // A copy of a live object shares the added members with it, so that they need to be put back.
        if (ReferenceEquals(copy.BaseObject, value.BaseObject) && value.BaseObject is not PSCustomObject) undo.Push(() => SetMembers(value, own));
        SetMembers(copy, own.Select(p => computed.FindIndex(c => c.Name.Equals(p.Name, StringComparison.OrdinalIgnoreCase)) is >= 0 and var i ? new PSNoteProperty(p.Name, computed[i].Value) : p)
            .Concat(computed.Where(c => !Array.Exists(own, p => p.Name.Equals(c.Name, StringComparison.OrdinalIgnoreCase))).Select(static c => new PSNoteProperty(c.Name, c.Value))));
        return copy;
    }

    /// <summary>What was added to this one object. IsInstance is also true of the properties its .NET type has.</summary>
    private static IEnumerable<PSPropertyInfo> Own(PSObject value) => value.Properties.Where(static p => p.IsInstance && p is not PSProperty);

    /// <summary>Gives the object exactly these members of its own, in this order.</summary>
    private static void SetMembers(PSObject target, IEnumerable<PSPropertyInfo> members)
    {
        var wanted = members.ToArray();
        foreach (var name in Own(target).Select(static p => p.Name).ToArray()) target.Properties.Remove(name);
        foreach (var member in wanted) target.Properties.Add(member, preValidated: true);
    }

    /// <summary>
    /// For an object whose type name gives it an alias for a property it lacks, such as a custom object named
    /// System.Diagnostics.Process. The serializer throws on those, so send what can be read. The names get the
    /// prefix the host would add anyway, because the type table would add the alias again under the original ones.
    /// </summary>
    private static PSObject Plain(PSObject value, List<(string Name, object? Value)>? computed)
    {
        const string prefix = "Deserialized.";
        var plain = new PSObject();
        foreach (var property in value.Properties)
        {
            if (property is PSScriptProperty) continue;
            try { plain.Properties.Add(new PSNoteProperty(property.Name, property.Value), preValidated: true); }
            catch (ExtendedTypeSystemException) { /* A property that cannot be read is left out. */ }
        }
        foreach (var (name, result) in computed ?? new()) plain.Properties.Add(new PSNoteProperty(name, result), preValidated: true);
        plain.TypeNames.Clear();
        foreach (var name in value.TypeNames) plain.TypeNames.Add(name.StartsWith(prefix, StringComparison.Ordinal) ? name : prefix + name);
        return plain;
    }

    /// <summary>
    /// Remoting writes collections in collections to any depth, but its reader gives up at 50 and with it the whole
    /// connection. One such object must fail its command, not the session.
    /// </summary>
    private const int MaxDepth = 40;

    private static bool IsTooDeep(object? value, int levels)
    {
        ICollection? items = (value is PSObject p ? p.BaseObject : value) switch
        {
            IDictionary table => table.Values,
            IList list when list.GetType().GetElementType() is not { } element || !(element.IsPrimitive || element == typeof(string)) => list,
            _ => null,
        };
        if (items is null) return false;
        if (levels == 0) return true;
        foreach (var item in items) if (IsTooDeep(item, levels - 1)) return true;
        return false;
    }
}
