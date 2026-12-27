using System;
using System.IO;
using System.Management.Automation;
using System.Text;

namespace BinaryWidgets
{
    public enum PartGrade { Low, Mid, High }

    // No public parameterless constructor: with one, PowerShell rebuilds a Part from a deserialized property bag when it
    // binds a parameter, so a copy would pass for the live object.
    public sealed class Part
    {
        internal Part(string name) { Name = name; }
        public string Name { get; }
        public int Count { get; set; }
        public PartGrade Grade { get; set; }
    }

    [Cmdlet(VerbsCommon.Get, "BinaryPart"), OutputType(typeof(Part))]
    public sealed class GetBinaryPart : PSCmdlet, IDynamicParameters
    {
        public sealed class Extra { [Parameter] public int Multiplier { get; set; } = 1; }
        private Extra _extra;
        [Parameter(Position = 0)] public string[] Name { get; set; } = new[] { "bolt", "nut" };
        [Parameter] public PartGrade Grade { get; set; }
        [Parameter] public SwitchParameter Scaled { get; set; }
        public object GetDynamicParameters() { return Scaled ? _extra = new Extra() : null; }
        protected override void ProcessRecord()
        {
            foreach (var n in Name) WriteObject(new Part(n) { Count = n.Length * (_extra == null ? 1 : _extra.Multiplier), Grade = Grade });
        }
    }

    // Takes the real type: a deserialized copy cannot bind, only the live object can.
    [Cmdlet(VerbsData.Update, "BinaryPart"), OutputType(typeof(Part))]
    public sealed class UpdateBinaryPart : PSCmdlet
    {
        [Parameter(Mandatory = true, ValueFromPipeline = true)] public Part InputObject { get; set; }
        [Parameter] public int Count { get; set; }
        protected override void ProcessRecord() { InputObject.Count = Count; WriteObject(InputObject); }
    }

    // A live handle, which cannot be serialized (spec, open questions).
    [Cmdlet(VerbsCommon.Open, "BinaryStream"), OutputType(typeof(Stream))]
    public sealed class OpenBinaryStream : PSCmdlet
    {
        [Parameter(Position = 0)] public string Text { get; set; } = "stream text";
        protected override void ProcessRecord() { WriteObject(new MemoryStream(Encoding.UTF8.GetBytes(Text)), false); }
    }

    [Cmdlet(VerbsCommunications.Read, "BinaryStream"), OutputType(typeof(string))]
    public sealed class ReadBinaryStream : PSCmdlet
    {
        [Parameter(Mandatory = true, ValueFromPipeline = true)] public Stream InputObject { get; set; }
        protected override void ProcessRecord() { WriteObject(new StreamReader(InputObject).ReadToEnd()); }
    }

    // Compiled code is not limited by language mode; only the MXC policy holds it.
    [Cmdlet(VerbsCommunications.Read, "BinaryFile"), OutputType(typeof(string))]
    public sealed class ReadBinaryFile : PSCmdlet
    {
        [Parameter(Mandatory = true, Position = 0)] public string LiteralPath { get; set; }
        protected override void ProcessRecord() { WriteObject(File.ReadAllText(LiteralPath)); }
    }
}
