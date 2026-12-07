using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using Mono.Cecil;
using Mono.Cecil.Cil;

internal static class SavePaths
{
    // The pinned game's path builders concatenate literal path components.
    // Change their operands individually so shared strings used by other
    // systems (for example text escaping) keep their original meaning.
    static readonly Dictionary<string, int> Sites = new Dictionary<string, int> {
        { "Start", 6 }, { "GetSettingsPath", 2 }, { "GetLatestRGDGameFromBackupFolders", 2 },
        { "CreateSaveDateFolderPath", 1 }, { "ConvertOldSaveFileIntoNewFormat", 3 }, { "SaveWorld", 2 }
    };

    static void PatchFolders(ModuleDefinition module)
    {
        var type = module.GetType("SaveAndLoad");
        foreach (var item in Sites) {
            var matches = type.Methods.Where(m => m.Name == item.Key && m.HasBody)
                .SelectMany(m => m.Body.Instructions)
                .Where(i => i.OpCode == OpCodes.Ldstr && ((string)i.Operand).Contains("\\")).ToList();
            if (matches.Count != item.Value)
                throw new InvalidDataException("Unexpected path operands in SaveAndLoad." + item.Key);
            foreach (var op in matches)
                op.Operand = ((string)op.Operand).Replace('\\', '/');
        }
    }

    static void PatchShowFolder(ModuleDefinition module)
    {
        var method = module.GetType("LoadGameBox").Methods.Single(m => m.Name == "Button_OpenSaveFolderPath");
        var il = method.Body.Instructions;
        if (il[0].OpCode != OpCodes.Ldsfld || ((FieldReference)il[0].Operand).Name != "WorldPath"
                || !il.Any(i => i.OpCode == OpCodes.Ldstr && (string)i.Operand == "explorer.exe"))
            throw new InvalidDataException("Unexpected open-folder handler");
        var uri = new TypeReference("System", "Uri", module, module.AssemblyReferences.Single(r => r.Name == "netstandard"));
        var ctor = new MethodReference(".ctor", module.TypeSystem.Void, uri) { HasThis = true };
        ctor.Parameters.Add(new ParameterDefinition(module.TypeSystem.String));
        var absolute = new MethodReference("get_AbsoluteUri", module.TypeSystem.String, uri) { HasThis = true };
        var openUrl = module.GetMemberReferences().OfType<MethodReference>().First(m =>
            m.DeclaringType.FullName == "UnityEngine.Application" && m.Name == "OpenURL");
        // Keep the existing catch/log block and the first instruction, which
        // loads the current user's world directory and begins the try block.
        var leave = il.First(i => i.OpCode == OpCodes.Leave_S || i.OpCode == OpCodes.Leave);
        var gen = method.Body.GetILProcessor();
        while (il[1] != leave) gen.Remove(il[1]);
        gen.InsertBefore(leave, gen.Create(OpCodes.Newobj, ctor));
        gen.InsertBefore(leave, gen.Create(OpCodes.Callvirt, absolute));
        gen.InsertBefore(leave, gen.Create(OpCodes.Call, openUrl));
    }

    public static void Main(string[] args)
    {
        var resolver = new DefaultAssemblyResolver();
        resolver.AddSearchDirectory(Path.GetDirectoryName(Path.GetFullPath(args[0])));
        using (var assembly = AssemblyDefinition.ReadAssembly(args[0], new ReaderParameters { AssemblyResolver = resolver })) {
            PatchFolders(assembly.MainModule);
            PatchShowFolder(assembly.MainModule);
            assembly.Write(args[1]);
        }
    }
}
