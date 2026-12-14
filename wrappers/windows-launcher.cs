using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;

internal static class WindowsLauncher
{
    private static int Main(string[] args)
    {
        try
        {
            string launcher = typeof(WindowsLauncher).Assembly.Location;
            string script = Path.ChangeExtension(launcher, null).Replace('\\', '/');
            string root = Directory.GetParent(Path.GetDirectoryName(launcher)).FullName;
            string bash = File.ReadAllText(Path.Combine(root, "settings", "bash"));
            var startInfo = new ProcessStartInfo(bash)
            {
                Arguments = "--noprofile --norc -- " + QuoteArgument(script) + " " +
                    string.Join(" ", Array.ConvertAll(args, QuoteArgument)),
                UseShellExecute = false,
            };
            using (var process = Process.Start(startInfo))
            {
                process.WaitForExit();
                return process.ExitCode;
            }
        }
        catch (Exception error)
        {
            Console.Error.WriteLine("setup-bt: could not launch the tracing wrapper: " + error.Message);
            return 127;
        }
    }

    // Escape backslashes before a quote or the end of a quoted argument using
    // Windows command-line parsing rules. No command shell sees these arguments.
    private static string QuoteArgument(string arg)
    {
        return "\"" + Regex.Replace(arg, @"(\\*)(""|$)", match =>
            match.Groups[1].Value + match.Groups[1].Value +
            (match.Groups[2].Length == 0 ? "" : "\\\"")) + "\"";
    }
}
