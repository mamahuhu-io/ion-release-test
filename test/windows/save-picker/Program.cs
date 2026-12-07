using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using Ion.App;

// Links the actual production picker, not a copy. Interactive modes must run
// in the Windows desktop; no window automation or user file writes here.
class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        string? resultFile=args.Length>2?args[2]:null;
        void Report(object result){string json=JsonSerializer.Serialize(result);Console.WriteLine(json);if(resultFile!=null)File.WriteAllText(resultFile,json);}
        try
        {
            var type=typeof(SFTPSavePicker).GetNestedType("OpenFileName",BindingFlags.NonPublic)!;
            if(Marshal.SizeOf(type)!=152||Marshal.OffsetOf(type,"File").ToInt64()!=48)throw new Exception("OPENFILENAMEW 64-bit layout mismatch");
            foreach(string invalid in new[]{"bad\0name",new string('x',32768)})
            {
                try{SFTPSavePicker.Choose(0,invalid);throw new Exception("Invalid filename accepted");}catch(ArgumentException){}
            }
            if(args.Length==0){Report(new{passed=true,mode="layout",checks=3,architecture=RuntimeInformation.ProcessArchitecture.ToString()});return 0;}
            string target=Path.GetFullPath(args[1]);byte[]? before=File.Exists(target)?SHA256.HashData(File.ReadAllBytes(target)):null;
            string? selected=SFTPSavePicker.Choose(0,target);
            if(args[0]=="cancel"?selected!=null:!string.Equals(selected,target,StringComparison.OrdinalIgnoreCase))throw new Exception("Unexpected picker result");
            if(before==null?File.Exists(target):!File.Exists(target)||!before.SequenceEqual(SHA256.HashData(File.ReadAllBytes(target))))throw new Exception("Picker changed destination contents");
            Report(new{passed=true,mode=args[0],existing=before!=null,selected=selected!=null,architecture=RuntimeInformation.ProcessArchitecture.ToString()});return 0;
        }
        catch(Exception e){Report(new{passed=false,error=e.ToString()});return 1;}
    }
}
namespace Ion.Platform { static class UILanguage {public static string L(string chinese,string english)=>english;} }
