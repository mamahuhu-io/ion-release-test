using System.Text;
using System.Text.RegularExpressions;
using Ion.Platform;

static class RemoteDirectoryChecks
{
    public static void Run()
    {
        int checks=0;void Check(bool value,string label){if(!value)throw new Exception(label);checks++;Console.WriteLine("PASS P4a "+label);}
        static string Token(RemoteDirectoryTracker t)
        {string command=t.PrepareShellCommand();string script=Encoding.UTF8.GetString(Convert.FromBase64String(command.Split('\'')[3]));return Regex.Match(script,"IonCwd_([0-9A-F]{32})=").Groups[1].Value;}
        static byte[] Frame(string token,string value,string end="\a")=>Encoding.ASCII.GetBytes("\x1b]1337;SetUserVar=IonCwd_"+token+"="+Convert.ToBase64String(Encoding.UTF8.GetBytes(value))+end);
        var idle=new RemoteDirectoryTracker();idle.Observe(Frame(new string('A',32),"cwd:/wrong"));Check(idle.Current.State=="disabled","unarmed reports ignored");
        foreach(int chunk in new[]{1,2,3,7,64,32768})
        {
            var t=new RemoteDirectoryTracker();string n=Token(t);byte[] bytes=Frame(n,"cwd:/中文😀/space ' $(literal)","\x1b\\");
            for(int i=0;i<bytes.Length;i+=chunk)t.Observe(bytes.AsSpan(i,Math.Min(chunk,bytes.Length-i)));
            Check(t.Current.Path=="/中文😀/space ' $(literal)","arbitrary frame/UTF8 fragmentation "+chunk);
        }
        var tracker=new RemoteDirectoryTracker();string nonce=Token(tracker);
        void Feed(string value)=>tracker.Observe(Frame(nonce,value));
        tracker.Observe(Encoding.ASCII.GetBytes("\x1b]7;file://server/wrong\a"));Check(tracker.Current.Path==null,"ordinary OSC7 cannot set remote cwd");
        tracker.Observe(Frame(new string('0',32),"cwd:/wrong"));Check(tracker.Current.Path==null,"different session nonce rejected");
        byte[] split=Frame(nonce,"cwd:/wrong");tracker.Observe(split.AsSpan(0,20),0);tracker.Observe(split.AsSpan(20),1);Check(tracker.Current.Path==null,"stdout/stderr fragments cannot combine");
        tracker.Observe(Encoding.ASCII.GetBytes("\x18"),0);tracker.Observe(Encoding.ASCII.GetBytes("\x1bPtmux;"+Encoding.ASCII.GetString(Frame(nonce,"cwd:/wrong"))+"\x1b\\"));Check(tracker.Current.Path==null,"DCS-wrapped nested reports ignored");
        foreach(string value in new[]{"cwd:relative","cwd:/bad\npath","cwd:/bad\0path","cwd:/bad\u202epath","cwd:/bad\u2028path","unrecognized"})
        {Feed(value);Check(tracker.Current.Path==null,"invalid payload rejected: "+value.Split(':')[0]);}
        tracker.Observe(Encoding.ASCII.GetBytes("\x1b]1337;SetUserVar=IonCwd_"+nonce+"=////\a"));Check(tracker.Current.Path==null,"invalid UTF8 rejected");
        tracker.Observe(Encoding.ASCII.GetBytes("\x1b]"+new string('X',25000)+"\a"));Feed("cwd:/valid");Check(tracker.Current.Path=="/valid","oversize frame bounded and parser recovers");
        tracker.Input();Check(tracker.Current.State=="busy"&&tracker.Current.Path==null,"local input immediately invalidates stale directory");
        Feed("cwd:/restored");Check(tracker.Current.Path=="/restored","outer prompt restores directory");
        Feed("suspended");Check(tracker.Current.Path==null&&tracker.Current.State=="suspended","multiplexer suspension clears directory");
        Feed("cwd:/again");Feed("busy");Check(tracker.Current.Path==null,"preexec busy clears directory");
        Feed("disabled");Check(tracker.Current.State=="disabled","remote off hook clears directory");
        Feed("cwd:/late-disabled");Check(tracker.Current.Path==null,"remote off invalidates previous token");
        string previous=nonce;nonce=Token(tracker);tracker.Observe(Frame(previous,"cwd:/old"));Check(tracker.Current.Path==null,"rearming invalidates previous hook token");
        Feed("cwd:/new");Check(tracker.Current.Path=="/new","new generation accepted");
        tracker.Close();Feed("cwd:/late");Check(tracker.Current.State=="closed"&&tracker.Current.Path==null,"late reports cannot resurrect disconnected session");
        bool closed=false;try{tracker.PrepareShellCommand();}catch(ObjectDisposedException){closed=true;}Check(closed,"closed tracker cannot rearm");
        static byte[] Standard(string value)=>Encoding.UTF8.GetBytes("\x1b]7;"+value+"\a");
        var standard=new RemoteDirectoryTracker("A2","server.example");standard.Observe(Standard("file://server.example/srv/app"));Check(standard.Current.Path=="/srv/app","bound standard OSC7 needs no temporary setup command");
        standard.Input();Check(standard.Current.State=="busy"&&standard.Current.Path==null,"standard input invalidates stale cwd");
        standard.Observe(Standard("file://A2/srv/%E4%B8%AD%E6%96%87%20space"));Check(standard.Current.Path=="/srv/中文 space","standard file URL decodes Unicode and spaces for bound alias");
        standard.Observe(Standard("file://other.example/foreign"));Check(standard.Current is{State:"suspended",Path:null},"foreign host suspends following without rebinding the session");
        foreach(string url in new[]{"file:///local","file://A2:22/port","file://user@A2/user","file://A2/bad%0Apath","file://A2/bad%FF","file://A2/bad%XY","file://A2/bad?query","file://A2/bad#fragment"})
        {standard.Observe(Standard(url));Check(standard.Current.Path==null,"invalid standard URL rejected: "+url);}
        standard.Observe(Standard("kitty-shell-cwd://A2/srv/中文%literal"));Check(standard.Current.Path=="/srv/中文%literal","kitty literal UTF8 preserves percent characters");
        var fragmented=new RemoteDirectoryTracker("server");foreach(byte b in Standard("file://server/中文"))fragmented.Observe([b]);Check(fragmented.Current.Path=="/中文","standard raw UTF8 survives byte fragmentation");
        string privateToken=Token(standard);standard.Observe(Standard("file://A2/ignored"));Check(standard.Current.Path==null,"explicit private reporting retains precedence over standard OSC7");
        standard.Observe(Frame(privateToken,"disabled"));standard.Observe(Standard("file://A2/off"));Check(standard.Current is{State:"disabled",Path:null},"explicit private off cannot be resurrected by ordinary reports");
        fragmented.Close();fragmented.Observe(Standard("file://server/late"));Check(fragmented.Current.State=="closed","standard reports cannot revive a closed session");
        Console.WriteLine($"PASS P4a {checks} checks");
    }
}
