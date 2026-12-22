namespace Wslbin.Tests;

// wsl/complete.sh, run by Git Bash without WSL, with a completion function that evaluates the words of the command
// line, as the ones of docker, kubectl and gh do. What was typed is text for it: nothing in it may run. The payloads
// only make an empty file X in the folder of the test. Without Git Bash the tests are skipped, unless
// WSLBIN_REQUIRE_TOOLS=1.
public class CompletionScriptTests(ExeFixture fixture)
{
    // the body of the function that completes "tool"
    const string Evaluating =
        """printf '%s\n' "${COMP_WORDS[@]}" > words.txt; printf '%s' "$COMP_LINE" > line.txt; local r="${COMP_WORDS[0]} ${COMP_WORDS[*]:1}"; eval "$r" >/dev/null 2>&1""";

    static string Quote(string text) => "'" + text.Replace("'", "'\\''", StringComparison.Ordinal) + "'";

    // Completes words[cword] in the folder and returns the candidates.
    static async Task<string[]> Complete(string folder, int cword, string[] words, string function = Evaluating, string options = "")
    {
        Tools.GitBash();
        string complete = await File.ReadAllTextAsync(Path.Combine(ExeFixture.RepositoryRoot, "wsl", "complete.sh"), TestContext.Current.CancellationToken);
        string script = string.Join('\n',
            $"set -- {cword} {string.Join(' ', words.Select(Quote))}",
            """tool() { printf '%s\0' "$@" > args.bin; }""",
            "marker() { : > X; }",
            $"_t() {{ {function}; }}",
            $"complete {options} -F _t tool",
            complete);
        RunResult r = await Tools.RunGitBashAsync(script, folder);
        Assert.True(r.ExitCode == 0, r.Err);
        return r.Out.Split('\n', StringSplitOptions.RemoveEmptyEntries);
    }

    static void AssertNothingRan(string folder) => Assert.False(File.Exists(Path.Combine(folder, "X")), "the text that was typed was run");

    static Task<string> ReadAsync(string folder, string name) => File.ReadAllTextAsync(Path.Combine(folder, name), TestContext.Current.CancellationToken);

    [Theory]
    [InlineData("a;touch X")]
    [InlineData("`touch X`")]
    [InlineData("a>X")]
    [InlineData("a|touch X")]
    [InlineData("a&touch X")]
    [InlineData("a$(touch X)")]
    [InlineData("it's;touch X")]
    [InlineData("\";touch X;\"")]
    [InlineData("a\ntouch X")]
    public async Task Text_typed_as_an_argument_is_never_run_by_a_completion_function(string payload)
    {
        string current = Runner.NewDir(fixture);
        await Complete(current, 1, ["tool", payload]);
        AssertNothingRan(current);

        string earlier = Runner.NewDir(fixture);
        await Complete(earlier, 2, ["tool", payload, "z"]);
        Assert.True(File.Exists(Path.Combine(earlier, "words.txt")), "the completion function was not called");
        AssertNothingRan(earlier);
    }

    // the whole current word counts, not only the piece after the last = or :
    [Theory]
    [InlineData("`marker`=b")]
    [InlineData("--f=`marker`:b")]
    public async Task A_current_word_that_cannot_be_quoted_is_kept_from_the_function_as_a_whole(string payload)
    {
        string folder = Runner.NewDir(fixture);
        await Complete(folder, 1, ["tool", payload]);
        AssertNothingRan(folder);
    }

    // as ninja does: the first eval removes the quoting, the second sees the text in quotes
    [Fact]
    public async Task A_function_that_evals_its_words_twice_runs_nothing()
    {
        string folder = Runner.NewDir(fixture);
        await Complete(folder, 2, ["tool", "`touch X`", "z"], """local d r; eval "d=${COMP_WORDS[1]}"; eval "tool \"$d\"" """);
        Assert.True(File.Exists(Path.Combine(folder, "args.bin")), "the completion function was not called");
        AssertNothingRan(folder);
    }

    // eval x=$word takes what follows a blank for a command
    [Theory]
    [InlineData("a touch X")]
    [InlineData("a marker")]
    public async Task A_blank_in_an_earlier_word_does_not_start_a_command(string payload)
    {
        string folder = Runner.NewDir(fixture);
        await Complete(folder, 2, ["tool", payload, "z"], """: > called; eval "x=${COMP_WORDS[1]}" """);
        Assert.True(File.Exists(Path.Combine(folder, "called")), "the completion function was not called");
        AssertNothingRan(folder);
    }

    // make -C "sub dir" and git -C "sub dir" use the word as it stands
    [Fact]
    public async Task A_path_with_a_blank_in_an_earlier_word_reaches_the_function_as_it_is()
    {
        string folder = Runner.NewDir(fixture);
        Directory.CreateDirectory(Path.Combine(folder, "sub dir"));
        await Complete(folder, 2, ["tool", "sub dir", "z"]);
        Assert.Equal("tool\nsub dir\nz\n", await ReadAsync(folder, "words.txt"));
    }

    [Fact]
    public async Task The_current_word_reaches_the_function_quoted()
    {
        string folder = Runner.NewDir(fixture);
        await Complete(folder, 1, ["tool", "a (b)"]);
        Assert.Equal("a (b)\0", await ReadAsync(folder, "args.bin"));
    }

    [Fact]
    public async Task Words_are_split_at_the_equals_sign_and_the_colon_only()
    {
        string split = Runner.NewDir(fixture);
        await Complete(split, 1, ["tool", "--f=x:y"]);
        Assert.Equal("tool\n--f\n=\nx\n:\ny\n", await ReadAsync(split, "words.txt"));
        Assert.Equal("tool --f=x:y", await ReadAsync(split, "line.txt"));

        string whole = Runner.NewDir(fixture);
        await Complete(whole, 1, ["tool", "a;b|c"]);
        Assert.Equal("tool\na\\;b\\|c\n", await ReadAsync(whole, "words.txt"));
    }

    [Theory]
    [InlineData("sub d", "sub dir/")]
    [InlineData("sub dir/", "sub dir/in sub")]
    [InlineData("папка", "папка один/")]
    [InlineData("it'", "it's/")]
    [InlineData("it's/", "it's/in it")]
    [InlineData("--f=a", "--f=a=b/")]
    [InlineData("q(", "q(x86)/")]
    [InlineData("q(x86)/", "q(x86)/in q")]
    [InlineData("br[", "br[1]/")]
    [InlineData("do$", "do$x/")]
    public async Task File_names_complete_whatever_they_hold(string typed, string expected)
    {
        string folder = Runner.NewDir(fixture);
        foreach ((string dir, string file) in new[] { ("sub dir", "in sub"), ("папка один", "файл"), ("it's", "in it"), ("a=b", "in a"), ("q(x86)", "in q"), ("br[1]", "in br"), ("do$x", "in do") })
        {
            Directory.CreateDirectory(Path.Combine(folder, dir));
            await File.WriteAllTextAsync(Path.Combine(folder, dir, file), "x", TestContext.Current.CancellationToken);
        }
        // a command without a completion: file names
        Assert.Contains(expected, await Complete(folder, 1, ["nosuch", typed]));
    }

    // What is offered for a word that is kept from the functions must not come from "compgen -f": bash 5.3 runs the
    // command in $((a[$(command)]))/f while it looks for the files. "-o default" falls back to file names too.
    [Theory]
    [InlineData("$(marker)/")]
    [InlineData("`marker`/")]
    [InlineData("$((a[$(marker)]))/f")]
    [InlineData("${a[$(marker)]}/f")]
    [InlineData("--f=$((a[$(marker)]))/f")]
    public async Task Looking_for_file_names_runs_nothing(string payload)
    {
        string without = Runner.NewDir(fixture);
        await Complete(without, 1, ["nosuch", payload]);
        AssertNothingRan(without);

        string fallback = Runner.NewDir(fixture);
        await Complete(fallback, 1, ["tool", payload], options: "-o default");
        AssertNothingRan(fallback);
    }

    [Fact]
    public async Task A_name_that_looks_like_a_command_is_offered_and_not_run()
    {
        string folder = Runner.NewDir(fixture);
        Directory.CreateDirectory(Path.Combine(folder, "$(marker)"));
        Assert.Contains("$(marker)/", await Complete(folder, 1, ["nosuch", "$("]));
        AssertNothingRan(folder);
    }
}
