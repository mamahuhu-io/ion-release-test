using System.Runtime.InteropServices;
namespace Ion.Platform;
internal static partial class SSHNative
{
    const string Dll = "ion-windows-ssh.dll";
    internal const int Again = -37;
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] internal delegate nint IoCallback(nuint socket, IntPtr bytes, nuint size, int flags, IntPtr context);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] internal delegate void KeyboardCallback(IntPtr name, int nameSize, IntPtr instruction, int instructionSize, int count, IntPtr prompts, IntPtr responses, IntPtr context);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] internal delegate int SignCallback(IntPtr session, out IntPtr signature, out nuint signatureSize, IntPtr data, nuint dataSize, IntPtr context);
    [DllImport(Dll, EntryPoint = "ion_ssh_publickey", CallingConvention = CallingConvention.Cdecl)] internal static extern int PublicKey(IntPtr session, byte[] user, byte[] key, nuint size, SignCallback callback);
    [DllImport(Dll, EntryPoint = "ion_ssh_alive_config", CallingConvention = CallingConvention.Cdecl)] internal static extern void AliveConfig(IntPtr session, uint seconds);
    [DllImport(Dll, EntryPoint = "ion_ssh_alive", CallingConvention = CallingConvention.Cdecl)] internal static extern int Alive(IntPtr session);
    [DllImport(Dll, EntryPoint = "ion_ssh_mem_free", CallingConvention = CallingConvention.Cdecl)] internal static extern void FreeMemory(IntPtr memory);
    [StructLayout(LayoutKind.Sequential)] internal struct Prompt { internal IntPtr Text; internal nuint Length; internal byte Echo; }
    [DllImport(Dll, EntryPoint = "ion_ssh_active", CallingConvention = CallingConvention.Cdecl)] internal static extern int Active();
    [DllImport(Dll, EntryPoint = "ion_ssh_prompt_size", CallingConvention = CallingConvention.Cdecl)] internal static extern int PromptSize();
    [DllImport(Dll, EntryPoint = "ion_ssh_response_size", CallingConvention = CallingConvention.Cdecl)] internal static extern int ResponseSize();
    [DllImport(Dll, EntryPoint = "ion_ssh_new", CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr New();
    [DllImport(Dll, EntryPoint = "ion_ssh_alloc", CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr Alloc(nuint n);
    [DllImport(Dll, EntryPoint = "ion_ssh_callbacks", CallingConvention = CallingConvention.Cdecl)] internal static extern void Callbacks(IntPtr s, IntPtr send, IntPtr recv);
    [DllImport(Dll, EntryPoint = "ion_ssh_preference", CallingConvention = CallingConvention.Cdecl)] internal static extern int Preference(IntPtr s, int kind, [MarshalAs(UnmanagedType.LPUTF8Str)] string list);
    [DllImport(Dll, EntryPoint = "ion_ssh_handshake", CallingConvention = CallingConvention.Cdecl)] internal static extern int Handshake(IntPtr s, nuint socket);
    [DllImport(Dll, EntryPoint = "ion_ssh_errno", CallingConvention = CallingConvention.Cdecl)] internal static extern int Errno(IntPtr s);
    [DllImport(Dll, EntryPoint = "ion_ssh_methods", CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr Methods(IntPtr s, int kind);
    [DllImport(Dll, EntryPoint = "ion_ssh_hostkey", CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr Hostkey(IntPtr s, out nuint length, out int type);
    [DllImport(Dll, EntryPoint = "ion_ssh_auth_list", CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr AuthList(IntPtr s, byte[] user, uint length);
    [DllImport(Dll, EntryPoint = "ion_ssh_password", CallingConvention = CallingConvention.Cdecl)] internal static extern int Password(IntPtr s, byte[] user, uint length, byte[] password, uint size);
    [DllImport(Dll, EntryPoint = "ion_ssh_key", CallingConvention = CallingConvention.Cdecl)] internal static extern int Key(IntPtr s, byte[] user, nuint length, byte[] key, nuint size, byte[] passphrase);
    [DllImport(Dll, EntryPoint = "ion_ssh_keyboard", CallingConvention = CallingConvention.Cdecl)] internal static extern int Keyboard(IntPtr s, byte[] user, uint length, KeyboardCallback callback);
    [DllImport(Dll, EntryPoint = "ion_ssh_channel", CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr Channel(IntPtr s);
    [DllImport(Dll, EntryPoint = "ion_ssh_forward", CallingConvention = CallingConvention.Cdecl)] internal static extern IntPtr Forward(IntPtr s, [MarshalAs(UnmanagedType.LPUTF8Str)] string host, int port);
    [DllImport(Dll, EntryPoint = "ion_ssh_pty", CallingConvention = CallingConvention.Cdecl)] internal static extern int Pty(IntPtr c, int cols, int rows);
    [DllImport(Dll, EntryPoint = "ion_ssh_exec", CallingConvention = CallingConvention.Cdecl)] internal static extern int Exec(IntPtr c,[MarshalAs(UnmanagedType.LPUTF8Str)] string command);
    [DllImport(Dll, EntryPoint = "ion_ssh_channel_free", CallingConvention = CallingConvention.Cdecl)] internal static extern int ChannelFree(IntPtr c);
    [DllImport(Dll, EntryPoint = "ion_ssh_shell", CallingConvention = CallingConvention.Cdecl)] internal static extern int Shell(IntPtr c);
    [DllImport(Dll, EntryPoint = "ion_ssh_resize", CallingConvention = CallingConvention.Cdecl)] internal static extern int Resize(IntPtr c, int cols, int rows);
    [DllImport(Dll, EntryPoint = "ion_ssh_read", CallingConvention = CallingConvention.Cdecl)] internal static extern nint Read(IntPtr c, int stream, IntPtr bytes, nuint size);
    [DllImport(Dll, EntryPoint = "ion_ssh_write", CallingConvention = CallingConvention.Cdecl)] internal static extern nint Write(IntPtr c, IntPtr bytes, nuint size);
    [DllImport(Dll, EntryPoint = "ion_ssh_eof", CallingConvention = CallingConvention.Cdecl)] internal static extern int Eof(IntPtr c);
    [DllImport(Dll, EntryPoint = "ion_ssh_exit", CallingConvention = CallingConvention.Cdecl)] internal static extern int Exit(IntPtr c);
    [DllImport(Dll, EntryPoint = "ion_ssh_free", CallingConvention = CallingConvention.Cdecl)] internal static extern int Free(IntPtr s);
}
