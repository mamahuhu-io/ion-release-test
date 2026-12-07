using Ion.Platform;
static class SFTPTextComparisonChecks
{
    public static void Run()
    {
        int count=0;void Check(bool ok,string name){if(!ok)throw new Exception(name);count++;Console.WriteLine("PASS text comparison "+name);}
        var same=new SFTPTextComparison("a\nb\n","a\nb\n");Check(same.Differences.Count==0&&same.Rows.Count==2,"equal text and terminal newline");
        var inserted=new SFTPTextComparison("a\nb\nc","a\nnew\nb\nc");Check(inserted.Differences.Count==1&&inserted.Pairs[1] is{Kind:"added",LocalLine:null,RemoteLine:2}&&inserted.Pairs[2] is{LocalLine:2,RemoteLine:3,Kind:"equal"},"insertion aligns following lines and preserves distinct line numbers");
        var removed=new SFTPTextComparison("a\nold\nb","a\nb");Check(removed.Pairs[1].Kind=="removed"&&removed.Differences.Count==1,"deletion is one difference group");
        var changed=new SFTPTextComparison("one\nold\nkeep\nlast","one\nnew\nkeep\nend");Check(changed.Differences.Count==2&&changed.Differences[1].LocalStart==4,"separated changes make separate groups");
        var group=new SFTPTextComparison("a\nb\nc","x\ny\nc");Check(group.Differences.Count==1&&group.Differences[0].LocalEnd==2,"adjacent replacements grouped");
        Check(new SFTPTextComparison(null,"a").Pairs.Single().Kind=="added","missing local side");Check(new SFTPTextComparison("","").Rows.Count==0,"empty files");
        Check(new SFTPTextComparison("a\r\nb\r\n","a\nb\n").Differences.Count==0,"line ending differences do not invent text changes");
        var navigation=new SFTPTextNavigation();navigation.Reset(2);navigation.MoveSearch(3,true);Check(navigation.DifferenceIndex==0&&navigation.SearchIndex==0,"independent navigation cursors");Check(navigation.MoveDifference(2,false)&&navigation.DifferenceIndex==1,"backward difference wrap");Check(navigation.MoveDifference(2,true)&&navigation.DifferenceIndex==0,"forward difference wrap");navigation.ResetSearch(2);navigation.MoveSearch(2,false);Check(navigation.SearchIndex==1&&navigation.DifferenceIndex==0,"search wrap independent of difference");navigation.ResetSearch(0);Check(navigation.SearchIndex==-1,"zero matches resets search cursor");
        var search=changed.Search("ONE");Check(search.Targets.Length==1,"case insensitive matches count a paired line once");Check(changed.Search("absent").Targets.Length==0&&changed.Search("").Targets.Length==0,"no matches and empty query");
        string longLine=new string('x',255)+"😀needle"+new string('y',600);var longModel=new SFTPTextComparison(longLine,longLine);Check(string.Concat(longModel.Rows.Select(r=>r.Left))==longLine,"long lines preserve surrogate pair and original content");Check(longModel.Search("😀needle").Targets.Length==1&&longModel.Search("😀needle").Highlighted.Count==2,"search spans segment boundary and has one logical target");
        var tail=new SFTPTextComparison(new string('x',12000)+"old",new string('x',12000)+"new");Check(tail.Differences.Single().FirstRow>40,"long-line difference skips equal leading segments");
        var many=new SFTPTextComparison(string.Join('\n',Enumerable.Repeat("a",3000)),string.Join('\n',Enumerable.Repeat("b",3000)));Check(!many.ComparisonAvailable&&many.Differences.Count==0&&many.Rows.Count==3000,"complex comparison keeps full readable content without false differences");Check(many.Search("b").Targets.Length==3000,"search works when difference calculation unavailable");
        var prefix=new SFTPTextComparison(string.Join('\n',Enumerable.Range(0,3000)),string.Join('\n',Enumerable.Range(0,3000))+"\nnew");Check(prefix.ComparisonAvailable&&prefix.Differences.Count==1,"large equal prefix avoids quadratic table");
        Console.WriteLine($"TEXT_COMPARISON_CHECKS={count}");
    }
}
