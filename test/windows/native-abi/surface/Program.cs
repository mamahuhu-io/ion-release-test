using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

// Deliberately loads the DLL from a separate clean, Unicode path; never CWD.
// This is an ABI acceptance client, not the final WinUI lifetime binding.
static class Program
{
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate uint Version();
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate IntPtr Message(int status);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Create(uint cols, uint rows, out ulong handle);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Destroy(ulong handle);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Feed(ulong handle, IntPtr bytes, nuint length);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Resize(ulong handle, uint cols, uint rows);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Read(ulong handle, IntPtr bytes, nuint capacity, out nuint written);
    static void Check(bool ok, string name) { if (!ok) throw new Exception(name); }
    static T Export<T>(IntPtr dll, string name) where T : Delegate => Marshal.GetDelegateForFunctionPointer<T>(NativeLibrary.GetExport(dll, "ion_core_" + name));
    static void Main(string[] args)
    {
        Check(OperatingSystem.IsWindows() && args.Length == 2 && Path.IsPathFullyQualified(args[0]), "absolute Windows DLL path required");
        string dllPath = Path.GetFullPath(args[0]);
        Check(!File.Exists(Path.Combine(AppContext.BaseDirectory, "ion-windows-core.dll")), "DLL must be separate from probe runtime");
        bool missingRejected = false;
        try { NativeLibrary.Load(dllPath + ".missing"); } catch (DllNotFoundException) { missingRejected = true; }
        Check(missingRejected, "missing DLL diagnostic");
        bool mismatchRejected = false;
        try { IntPtr wrong = NativeLibrary.Load(Path.GetFullPath(args[1])); NativeLibrary.Free(wrong); }
        catch (BadImageFormatException) { mismatchRejected = true; }
        catch (DllNotFoundException) { mismatchRejected = true; }
        Check(mismatchRejected, "opposite architecture DLL rejected");
        IntPtr dll = NativeLibrary.Load(dllPath, typeof(Program).Assembly, DllImportSearchPath.UseDllDirectoryForDependencies | DllImportSearchPath.System32);
        try
        {
            var version = Export<Version>(dll, "abi_version");
            var message = Export<Message>(dll, "status_message");
            var create = Export<Create>(dll, "surface_create");
            var destroy = Export<Destroy>(dll, "surface_destroy");
            var feed = Export<Feed>(dll, "surface_feed");
            var resize = Export<Resize>(dll, "surface_resize");
            var read = Export<Read>(dll, "surface_read");
            Check(version() == 1 && IntPtr.Size == 8, "ABI version and pointer width");
            Check(Marshal.PtrToStringUTF8(message(2))!.Contains("handle"), "error text");
            Check(create(0, 24, out ulong invalid) == 1 && invalid == 0, "bad dimensions");
            for (int cycle = 0; cycle < 100; cycle++)
            {
                Check(create(80, 24, out ulong a) == 0, "create a");
                try
                {
                    Check(create(80, 24, out ulong b) == 0 && b != a, "isolated b");
                    try
                    {
                        byte[] input = Encoding.UTF8.GetBytes("\x1b[31mIon\x1b[0m\r\n中文");
                        IntPtr one = Marshal.AllocHGlobal(1);
                        try { foreach (byte value in input) { Marshal.WriteByte(one, value); Check(feed(a, one, 1) == 0, "split VT/UTF8"); } }
                        finally { Marshal.FreeHGlobal(one); }
                        Check(read(b, IntPtr.Zero, 0, out nuint empty) == 0 && empty == 0, "isolation");
                        Check(read(a, IntPtr.Zero, 0, out nuint needed) == 4 && needed > 0, "size query");
                        IntPtr output = Marshal.AllocHGlobal(checked((int)needed));
                        try
                        {
                            Marshal.WriteByte(output, 0xaa);
                            Check(read(a, output, 1, out _) == 4 && Marshal.ReadByte(output) == 0xaa, "short buffer untouched");
                            Check(read(a, output, needed, out nuint written) == 0, "read snapshot");
                            byte[] result = new byte[checked((int)written)]; Marshal.Copy(output, result, 0, result.Length);
                            Check(Encoding.UTF8.GetString(result) == "Ion\n中文", "real terminal parse result");
                        }
                        finally { Marshal.FreeHGlobal(output); }
                        Check(resize(a, 40, 10) == 0 && resize(a, 0, 10) == 1, "resize");
                        Check(feed(a, IntPtr.Zero, 1) == 1, "null payload");
                    }
                    finally { Check(destroy(b) == 0, "destroy b"); }
                }
                finally { Check(destroy(a) == 0, "destroy a"); }
                Check(destroy(a) == 2 && feed(a, IntPtr.Zero, 0) == 2, "stale handle");
            }
            Console.WriteLine(JsonSerializer.Serialize(new { passed = true, architecture = RuntimeInformation.ProcessArchitecture.ToString(), abi = version(), cycles = 100, missingRejected, mismatchRejected, terminal = "VT + split UTF8 + isolated ownership + resize + bounded snapshot" }));
        }
        finally { NativeLibrary.Free(dll); }
        // Re-load after all objects were destroyed and module released.
        dll = NativeLibrary.Load(dllPath); NativeLibrary.Free(dll);
        Console.WriteLine("PASS: native module released and reloaded");
    }
}
