// AgentLab.cs - Windows front end for the agent sandbox (C:\agentlab). Build: C:\agentlab\app\build-app.ps1
// C# 5 / .NET Framework 4.x (the csc.exe that ships with Windows). No dependencies beyond the framework.
//
// It only drives the existing scripts in C:\agentlab\scripts and the ssh entries in ~/.ssh/config:
//   System tab - status of gw / agent / llama-server / Mullvad latch; start/stop VMs, model, latch; checks; reset.
//   Chats tab  - OpenCode chat history from the agent VM (agentlab-history), and buttons that open OpenCode in a new
//                terminal window (agentlab-chat over ssh, launched WITHOUT admin rights) in a chosen workspace (Workspace.cs).
//   Setup tab  - AgentSetup.cs.   Models tab - ModelsPanel.cs (llama-models.ps1).
// Anything that comes back from the VM (chat text, paths, ids) is untrusted: shown as plain text only, and
// validated against strict patterns before it is ever put on a command line. The API key is never read here.
using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle("AgentLab")]
[assembly: System.Reflection.AssemblyProduct("AgentLab")]
[assembly: System.Reflection.AssemblyVersion("1.0.0.0")]

namespace AgentLab
{
    static class Program
    {
        [STAThread]
        static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
        }
    }

    static class Paths
    {
        public const string Root = @"C:\agentlab";
        public const string Scripts = @"C:\agentlab\scripts";
        public const string Logs = @"C:\agentlab\logs";
        public const string App = @"C:\agentlab\app";
        public const string LlamaExe = @"C:\agentlab\llama.cpp\b12628\llama-server.exe";
        public static readonly string VBoxManage = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"Oracle\VirtualBox\VBoxManage.exe");
        public static readonly string Ssh = Path.Combine(Environment.SystemDirectory, @"OpenSSH\ssh.exe");
        public static readonly string PowerShell = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
    }

    class CmdResult
    {
        public int Code;
        public string Out = "";
        public string Err = "";
    }

    static class Cmd
    {
        // Run a program hidden, capture stdout/stderr (UTF-8), with a timeout.
        public static CmdResult Run(string file, string args, int timeoutMs)
        {
            var psi = new ProcessStartInfo(file, args);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.RedirectStandardInput = true;
            psi.RedirectStandardOutput = true;
            psi.RedirectStandardError = true;
            psi.StandardOutputEncoding = Encoding.UTF8;
            psi.StandardErrorEncoding = Encoding.UTF8;
            try
            {
                using (var p = Process.Start(psi))
                {
                    p.StandardInput.Close();
                    var so = p.StandardOutput.ReadToEndAsync();
                    var se = p.StandardError.ReadToEndAsync();
                    if (!p.WaitForExit(timeoutMs))
                    {
                        try { p.Kill(); } catch { }
                        return new CmdResult { Code = -1, Err = "timed out after " + (timeoutMs / 1000) + " s" };
                    }
                    p.WaitForExit();
                    return new CmdResult { Code = p.ExitCode, Out = so.Result, Err = se.Result };
                }
            }
            catch (Exception e)
            {
                return new CmdResult { Code = -1, Err = e.Message };
            }
        }

        public static CmdResult Ssh(string host, string remoteCommand, int timeoutMs)
        {
            return Run(Paths.Ssh, "-o BatchMode=yes -o ConnectTimeout=5 " + host + " " + remoteCommand, timeoutMs);
        }
    }

    static class Json
    {
        static readonly JavaScriptSerializer Js = new JavaScriptSerializer { MaxJsonLength = int.MaxValue, RecursionLimit = 256 };
        public static object Parse(string s) { return Js.DeserializeObject(s); }
        public static object Get(object o, params string[] path)
        {
            foreach (var k in path)
            {
                var d = o as IDictionary<string, object>;
                if (d == null || !d.ContainsKey(k)) return null;
                o = d[k];
            }
            return o;
        }
        public static string Str(object o) { return o == null ? "" : Convert.ToString(o); }
        public static long Num(object o) { try { return o == null ? 0 : Convert.ToInt64(o); } catch { return 0; } }
        public static IEnumerable<object> List(object o)
        {
            var a = o as IEnumerable;
            if (a == null || o is string) yield break;
            foreach (var x in a) yield return x;
        }
        public static string Compact(object o) { return o == null ? "" : Js.Serialize(o); }
    }

    static class Safe
    {
        public static readonly Regex Project = new Regex(@"^[A-Za-z0-9._-]{1,64}$");
        public static readonly Regex AgentDir = new Regex(@"^/home/agent(/[A-Za-z0-9._-]{1,128}){0,12}$");
        public static readonly Regex SessionId = new Regex(@"^ses_[A-Za-z0-9]{8,64}$");
    }

    class Status
    {
        public string Gw = "unknown", Agent = "unknown", Llama = "unknown", LlamaDetail = "", Latch = "unknown", Wg = "";
    }

    class MainForm : Form
    {
        // System tab
        readonly Label gwDot = new Label(), gwText = new Label();
        readonly Label agentDot = new Label(), agentText = new Label();
        readonly Label llamaDot = new Label(), llamaText = new Label();
        readonly Label latchDot = new Label(), latchText = new Label();
        readonly Label statusTime = new Label();
        readonly TextBox log = new TextBox();
        readonly List<Button> actionButtons = new List<Button>();
        // Chats tab
        readonly ComboBox projectBox = new ComboBox();
        readonly ListView sessions = new ListView();
        readonly RichTextBox transcript = new RichTextBox();
        readonly Label historyStatus = new Label();
        readonly Button resumeButton = new Button(), saveButton = new Button(), refreshHistoryButton = new Button(), deleteChatButton = new Button();
        readonly TabControl tabs = new TabControl();

        readonly Timer statusTimer = new Timer();
        bool actionRunning, statusRunning, historyRunning, historyLoadedOnce;
        Status last = new Status();

        public MainForm()
        {
            Text = "AgentLab - agent sandbox";
            Font = new Font("Segoe UI", 9.5f);
            AutoScaleMode = AutoScaleMode.Dpi;
            Size = new Size(1180, 820);
            MinimumSize = new Size(900, 600);
            StartPosition = FormStartPosition.CenterScreen;

            var sys = new TabPage("System");
            var chats = new TabPage("Agent chats");
            BuildSystemTab(sys);
            BuildChatsTab(chats);
            var setup = new TabPage("Agent setup");
            var setupPanel = new AgentSetupPanel(Log);
            setup.Controls.Add(setupPanel);
            tabs.TabPages.Add(sys);
            tabs.TabPages.Add(chats);
            tabs.TabPages.Add(setup);
            var models = new TabPage("Models");
            var modelsPanel = new ModelsPanel(Log);
            models.Controls.Add(modelsPanel);
            tabs.TabPages.Add(models);
            tabs.Dock = DockStyle.Fill;
            tabs.SelectedIndexChanged += delegate
            {
                if (tabs.SelectedTab == chats && !historyLoadedOnce) RefreshHistory();
                if (tabs.SelectedTab == setup && !setupPanel.Loaded) setupPanel.Reload();
                if (tabs.SelectedTab == models) modelsPanel.Reload();
            };
            Controls.Add(tabs);

            statusTimer.Interval = 15000;
            statusTimer.Tick += delegate { RefreshStatus(); };
            Shown += delegate
            {
                RefreshStatus(); statusTimer.Start(); Log("AgentLab ready. Status refreshes every 15 s.");
                var argv = Environment.GetCommandLineArgs().Skip(1).Select(a => a.ToLowerInvariant()).ToList();
                if (argv.Contains("--chats")) tabs.SelectedTab = chats;
                if (argv.Contains("--setup")) tabs.SelectedTab = setup;
                if (argv.Contains("--models")) tabs.SelectedTab = models;
            };
        }

        // ------------------------------------------------------------------ System tab
        void BuildSystemTab(TabPage page)
        {
            var statusBox = new GroupBox { Text = "Status", Dock = DockStyle.Top, Height = 170, Padding = new Padding(10) };
            var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 3, RowCount = 5 };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 190));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 28));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            AddStatusRow(grid, 0, "Gateway VM (gw)", gwDot, gwText);
            AddStatusRow(grid, 1, "Agent VM (agent)", agentDot, agentText);
            AddStatusRow(grid, 2, "Model (llama-server)", llamaDot, llamaText);
            AddStatusRow(grid, 3, "Internet latch", latchDot, latchText);
            statusTime.AutoSize = true; statusTime.ForeColor = Color.Gray;
            grid.Controls.Add(statusTime, 2, 4);
            statusBox.Controls.Add(grid);

            var actions = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Padding = new Padding(6), WrapContents = true };
            actions.Controls.Add(Group("Virtual machines",
                Btn("Start VMs", delegate { RunScript("Start VMs", "agentlab-vms.ps1", "-Action start"); }),
                Btn("Stop VMs", delegate
                {
                    if (Confirm("Shut down the agent VM and then gw?\n\nRunning OpenCode sessions in the VM will be closed."))
                        RunScript("Stop VMs", "agentlab-vms.ps1", "-Action stop");
                })));
            actions.Controls.Add(Group("Model",
                Btn("Start", delegate { RunScript("Start model", "start-llama.ps1", "-WaitMinutes 15"); }),
                Btn("Restart", delegate { RunScript("Restart model", "start-llama.ps1", "-Restart -WaitMinutes 15"); }),
                Btn("Stop", delegate { StopModel(); })));
            actions.Controls.Add(Group("Internet latch",
                Btn("Direct", delegate
                {
                    if (Confirm("Switch the agent to DIRECT internet?\n\nWebsites will see your home IP. Your home network, router and this PC (except the model) stay blocked."))
                        RunScript("Latch: direct", "Set-AgentNet.ps1", "-Mode direct");
                }),
                Btn("Mullvad", delegate
                {
                    if (Confirm("Switch the agent to MULLVAD only?\n\nIf the tunnel is down or no Mullvad config is installed, the agent will have NO internet."))
                        RunScript("Latch: mullvad", "Set-AgentNet.ps1", "-Mode mullvad");
                })));
            actions.Controls.Add(Group("Maintenance",
                Btn("Run all checks", delegate { RunScript("Run all checks", "check-all.ps1", ""); }),
                Btn("Reset agent...", delegate { ResetAgent(); }),
                Btn("Delete logs...", delegate { DeleteLogs(); }),
                Btn("Logs folder", delegate { Open("explorer.exe", Paths.Logs); }, false),
                Btn("README", delegate { Open("notepad.exe", Path.Combine(Paths.Root, "README.md")); }, false),
                Btn("Build log", delegate { Open("notepad.exe", Path.Combine(Paths.Root, "NOTES.md")); }, false)));

            var logBox = new GroupBox { Text = "Output", Dock = DockStyle.Fill, Padding = new Padding(8) };
            log.Multiline = true; log.ReadOnly = true; log.ScrollBars = ScrollBars.Both; log.WordWrap = false;
            log.Dock = DockStyle.Fill; log.Font = new Font("Consolas", 9.5f); log.BackColor = Color.FromArgb(250, 250, 250);
            logBox.Controls.Add(log);

            page.Padding = new Padding(8);
            page.Controls.Add(logBox);
            page.Controls.Add(actions);
            page.Controls.Add(statusBox);
        }

        void AddStatusRow(TableLayoutPanel grid, int row, string name, Label dot, Label text)
        {
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 26));
            var n = new Label { Text = name, AutoSize = true, Font = new Font(Font, FontStyle.Bold), Margin = new Padding(3, 5, 3, 3) };
            dot.Text = "\u25CF"; dot.AutoSize = true; dot.ForeColor = Color.Silver; dot.Font = new Font("Segoe UI", 12f); dot.Margin = new Padding(3, 0, 3, 0);
            text.Text = "checking..."; text.AutoSize = true; text.Margin = new Padding(3, 5, 3, 3);
            grid.Controls.Add(n, 0, row); grid.Controls.Add(dot, 1, row); grid.Controls.Add(text, 2, row);
        }

        GroupBox Group(string title, params Button[] buttons)
        {
            var g = new GroupBox { Text = title, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Padding = new Padding(6), Margin = new Padding(4) };
            var f = new FlowLayoutPanel { AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Dock = DockStyle.Fill, WrapContents = false };
            foreach (var b in buttons) f.Controls.Add(b);
            g.Controls.Add(f);
            return g;
        }

        Button Btn(string text, EventHandler onClick, bool isAction = true)
        {
            var b = new Button { Text = text, AutoSize = true, MinimumSize = new Size(90, 32), Margin = new Padding(3) };
            b.Click += onClick;
            if (isAction) actionButtons.Add(b);
            return b;
        }

        bool Confirm(string msg)
        {
            return MessageBox.Show(this, msg, "AgentLab", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) == DialogResult.OK;
        }

        void Open(string exe, string arg)
        {
            try { Process.Start(exe, "\"" + arg + "\""); }
            catch (Exception e) { Log("could not open " + arg + ": " + e.Message); }
        }

        void Log(string line)
        {
            if (InvokeRequired) { BeginInvoke(new Action<string>(Log), line); return; }
            if (log.TextLength > 2000000) log.Clear();
            log.AppendText(line + Environment.NewLine);
        }

        void SetActionsEnabled(bool on)
        {
            foreach (var b in actionButtons) b.Enabled = on;
        }

        // Run a PowerShell script from C:\agentlab\scripts, streaming its output into the Output box.
        async void RunScript(string title, string script, string args)
        {
            if (actionRunning) return;
            actionRunning = true;
            SetActionsEnabled(false);
            tabs.SelectedIndex = 0;
            Log("");
            Log("=== " + DateTime.Now.ToString("HH:mm:ss") + "  " + title + " ===");
            int code = await Task.Run(() =>
            {
                var psi = new ProcessStartInfo(Paths.PowerShell,
                    "-NoProfile -ExecutionPolicy Bypass -File \"" + Path.Combine(Paths.Scripts, script) + "\" " + args);
                psi.UseShellExecute = false; psi.CreateNoWindow = true;
                psi.RedirectStandardOutput = true; psi.RedirectStandardError = true; psi.RedirectStandardInput = true;
                try
                {
                    using (var p = new Process { StartInfo = psi })
                    {
                        p.OutputDataReceived += (s, e) => { if (e.Data != null) Log(e.Data); };
                        p.ErrorDataReceived += (s, e) => { if (e.Data != null) Log(e.Data); };
                        p.Start();
                        p.StandardInput.Close();
                        p.BeginOutputReadLine(); p.BeginErrorReadLine();
                        p.WaitForExit();
                        return p.ExitCode;
                    }
                }
                catch (Exception e) { Log("could not run " + script + ": " + e.Message); return -1; }
            });
            Log("=== " + title + (code == 0 ? " finished OK" : " finished with exit code " + code) + " ===");
            actionRunning = false;
            SetActionsEnabled(true);
            RefreshStatus();
        }

        async void StopModel()
        {
            if (!Confirm("Stop llama-server? The agent can't use the model until you start it again.")) return;
            int n = await Task.Run(() =>
            {
                int killed = 0;
                foreach (var p in Process.GetProcessesByName("llama-server"))
                {
                    try
                    {
                        if (string.Equals(p.MainModule.FileName, Paths.LlamaExe, StringComparison.OrdinalIgnoreCase)) { p.Kill(); killed++; }
                    }
                    catch { }
                }
                return killed;
            });
            Log(DateTime.Now.ToString("HH:mm:ss") + "  stopped llama-server (" + n + " process" + (n == 1 ? "" : "es") + ")");
            RefreshStatus();
        }

        async void ResetAgent()
        {
            var r = await Task.Run(() => Cmd.Run(Paths.VBoxManage, "snapshot agent list --machinereadable", 20000));
            if (!Regex.IsMatch(r.Out, "^SnapshotName[-0-9]*=\"clean-base\"", RegexOptions.Multiline))
            {
                MessageBox.Show(this, "There is no 'clean-base' snapshot of the agent VM yet, so there is nothing to reset to.\n\n" +
                    "It is taken at the end of the build (take-clean-base.ps1).", "AgentLab", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            if (Confirm("Reset the agent VM to 'clean-base'?\n\nEverything changed inside the VM since that snapshot is DISCARDED: files, " +
                        "installed packages and OpenCode chat history. This cannot be undone."))
                RunScript("Reset agent to clean-base", "reset-agent.ps1", "");
        }

        // ------------------------------------------------------------------ status
        async void RefreshStatus()
        {
            if (statusRunning) return;
            statusRunning = true;
            var st = await Task.Run(() => GetStatus());
            statusRunning = false;
            last = st;
            ShowStatus(st);
        }

        static string VmState(string vm)
        {
            var r = Cmd.Run(Paths.VBoxManage, "showvminfo " + vm + " --machinereadable", 20000);
            var m = Regex.Match(r.Out, "^VMState=\"([^\"]*)\"", RegexOptions.Multiline);
            return m.Success ? m.Groups[1].Value : "unknown";
        }

        static string HttpStatus(string url)
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create(url);
                req.Timeout = 2500; req.Proxy = null;
                using (var resp = (HttpWebResponse)req.GetResponse()) return ((int)resp.StatusCode).ToString();
            }
            catch (WebException e)
            {
                var resp = e.Response as HttpWebResponse;
                return resp != null ? ((int)resp.StatusCode).ToString() : "down";
            }
            catch { return "down"; }
        }

        static Status GetStatus()
        {
            var st = new Status();
            st.Gw = VmState("gw");
            st.Agent = VmState("agent");

            bool running = false;
            foreach (var p in Process.GetProcessesByName("llama-server"))
            {
                try { if (string.Equals(p.MainModule.FileName, Paths.LlamaExe, StringComparison.OrdinalIgnoreCase)) running = true; }
                catch { }
            }
            var h = HttpStatus("http://10.77.0.1:8080/health");
            st.Llama = !running ? "stopped" : (h == "200" ? "ready" : "loading");
            st.LlamaDetail = running ? "10.77.0.1:8080" : "";

            if (st.Gw == "running")
            {
                var r = Cmd.Ssh("gw", "sudo -n /usr/local/sbin/agentlab-netmode status", 20000);
                var m = Regex.Match(r.Out, @"^latch file:\s*(\S+)", RegexOptions.Multiline);
                st.Latch = m.Success ? m.Groups[1].Value : "unreachable";
                var w = Regex.Match(r.Out, @"^wg0:\s*(.+)$", RegexOptions.Multiline);
                st.Wg = w.Success ? w.Groups[1].Value.Trim() : "";
            }
            else st.Latch = "gw off";
            return st;
        }

        void ShowStatus(Status st)
        {
            Pill(gwDot, gwText, st.Gw, st.Gw == "running" ? Color.SeaGreen : Color.Silver);
            Pill(agentDot, agentText, st.Agent, st.Agent == "running" ? Color.SeaGreen : Color.Silver);
            if (st.Llama == "ready") Pill(llamaDot, llamaText, "ready  (" + st.LlamaDetail + ")", Color.SeaGreen);
            else if (st.Llama == "loading") Pill(llamaDot, llamaText, "starting / loading the model...", Color.DarkOrange);
            else Pill(llamaDot, llamaText, "stopped", Color.Silver);

            if (st.Latch == "direct")
                Pill(latchDot, latchText, "DIRECT  - agent internet via your home IP (home network, router and this PC blocked)", Color.DarkOrange);
            else if (st.Latch == "mullvad")
            {
                bool up = st.Wg.StartsWith("up, last handshake");
                Pill(latchDot, latchText, up ? "MULLVAD  - agent internet only through the tunnel (" + st.Wg + ")"
                                             : "MULLVAD  - tunnel NOT up: agent has no internet (" + st.Wg + ")",
                     up ? Color.SeaGreen : Color.Firebrick);
            }
            else if (st.Latch == "gw off") Pill(latchDot, latchText, "unknown (gw is off)", Color.Silver);
            else Pill(latchDot, latchText, st.Latch, Color.Firebrick);
            statusTime.Text = "updated " + DateTime.Now.ToString("HH:mm:ss");
        }

        static void Pill(Label dot, Label text, string s, Color c) { dot.ForeColor = c; text.Text = s; }

        // ------------------------------------------------------------------ Chats tab
        void BuildChatsTab(TabPage page)
        {
            var top = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Padding = new Padding(6), WrapContents = false };
            top.Controls.Add(new Label { Text = "Workspace:", AutoSize = true, Margin = new Padding(3, 9, 3, 3) });
            projectBox.Width = 280; projectBox.Text = Workspace.Default; projectBox.Margin = new Padding(3, 6, 3, 3);
            projectBox.Font = new Font("Consolas", 9.5f);
            top.Controls.Add(projectBox);
            var browse = new Button { Text = "Choose...", AutoSize = true, MinimumSize = new Size(90, 32) };
            browse.Click += delegate { ChooseWorkspace(); };
            top.Controls.Add(browse);
            var newChat = new Button { Text = "New chat in OpenCode", AutoSize = true, MinimumSize = new Size(170, 32) };
            newChat.Click += delegate { NewChat(); };
            top.Controls.Add(newChat);
            refreshHistoryButton.Text = "Refresh history"; refreshHistoryButton.AutoSize = true; refreshHistoryButton.MinimumSize = new Size(130, 32);
            refreshHistoryButton.Margin = new Padding(30, 3, 3, 3);
            refreshHistoryButton.Click += delegate { RefreshHistory(); };
            top.Controls.Add(refreshHistoryButton);
            historyStatus.AutoSize = true; historyStatus.ForeColor = Color.Gray; historyStatus.Margin = new Padding(10, 9, 3, 3);
            top.Controls.Add(historyStatus);

            var split = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Vertical };
            // SplitterDistance only sticks once the control has its real size.
            Shown += delegate { split.SplitterDistance = Math.Max(300, split.Width * 42 / 100); };
            page.Layout += delegate { if (split.Width > 0 && split.SplitterDistance < 250) split.SplitterDistance = Math.Max(300, split.Width * 42 / 100); };
            sessions.View = View.Details; sessions.FullRowSelect = true; sessions.HideSelection = false; sessions.MultiSelect = false;
            sessions.Dock = DockStyle.Fill;
            sessions.Columns.Add("Updated", 120);
            sessions.Columns.Add("Project", 130);
            sessions.Columns.Add("First prompt", 220);
            sessions.Columns.Add("Msgs", 50);
            sessions.Columns.Add("Outcome", 80);
            sessions.SelectedIndexChanged += delegate { ShowSelectedSession(); };
            sessions.DoubleClick += delegate { ResumeSelected(); };
            split.Panel1.Controls.Add(sessions);

            transcript.Dock = DockStyle.Fill; transcript.ReadOnly = true; transcript.BackColor = Color.White;
            transcript.Font = new Font("Segoe UI", 10f); transcript.DetectUrls = false; transcript.BorderStyle = BorderStyle.None;
            var bottom = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Padding = new Padding(4) };
            resumeButton.Text = "Continue this chat in OpenCode"; resumeButton.AutoSize = true; resumeButton.MinimumSize = new Size(220, 32); resumeButton.Enabled = false;
            resumeButton.Click += delegate { ResumeSelected(); };
            saveButton.Text = "Save as text..."; saveButton.AutoSize = true; saveButton.MinimumSize = new Size(120, 32); saveButton.Enabled = false;
            saveButton.Click += delegate { SaveTranscript(); };
            deleteChatButton.Text = "Delete chat..."; deleteChatButton.AutoSize = true; deleteChatButton.MinimumSize = new Size(120, 32); deleteChatButton.Enabled = false;
            deleteChatButton.Margin = new Padding(30, 3, 3, 3);
            deleteChatButton.Click += delegate { DeleteSelectedChat(); };
            bottom.Controls.Add(resumeButton); bottom.Controls.Add(saveButton); bottom.Controls.Add(deleteChatButton);
            split.Panel2.Controls.Add(transcript);
            split.Panel2.Controls.Add(bottom);

            page.Padding = new Padding(6);
            page.Controls.Add(split);
            page.Controls.Add(top);
        }

        // The workspace box takes ~/path, /home/agent/path, or a bare project name (= ~/work/<name>).
        void NewChat()
        {
            var dir = Workspace.Resolve(projectBox.Text);
            if (dir == null)
            {
                MessageBox.Show(this, "The workspace must be a folder inside /home/agent, e.g. ~/work/myproject or ~/scratch/test.\n" +
                    "Folder names may only use letters, digits, '.', '_' and '-' (not starting with '.').", "AgentLab");
                return;
            }
            projectBox.Text = Workspace.Short(dir);
            LaunchChat(dir, null);
        }

        void ChooseWorkspace()
        {
            if (last.Agent != "running") { MessageBox.Show(this, "The agent VM isn't running. Start the VMs first (System tab).", "AgentLab"); return; }
            using (var d = new WorkspaceDialog(projectBox.Text))
            {
                if (d.ShowDialog(this) != DialogResult.OK || d.Chosen == null) return;
                projectBox.Text = Workspace.Short(d.Chosen);
                LaunchChat(d.Chosen, null);
            }
        }

        void ResumeSelected()
        {
            if (sessions.SelectedItems.Count == 0) return;
            var row = (IDictionary<string, object>)sessions.SelectedItems[0].Tag;
            var dir = Json.Str(row["directory"]); var id = Json.Str(row["id"]);
            if (!Safe.AgentDir.IsMatch(dir) || !Safe.SessionId.IsMatch(id))
            {
                MessageBox.Show(this, "This session's folder or id contains characters the launcher won't pass on:\n" + dir, "AgentLab");
                return;
            }
            LaunchChat(dir, id);
        }

        // Opens a NEW terminal window running OpenCode in the VM (ssh -t agent-sandbox agentlab-chat ...).
        // Started through explorer.exe so the terminal runs as you WITHOUT admin rights (this app is elevated).
        void LaunchChat(string target, string sessionId)
        {
            if (last.Agent != "running") { MessageBox.Show(this, "The agent VM isn't running. Start the VMs first (System tab).", "AgentLab"); return; }
            if (last.Llama != "ready" && !Confirm("llama-server isn't ready, so OpenCode won't be able to answer yet. Open it anyway?")) return;
            var remote = "agentlab-chat " + target + (sessionId != null ? " " + sessionId : "");
            var launcher = Path.Combine(Paths.App, "launch-chat.cmd");
            File.WriteAllText(launcher,
                "@echo off\r\n" +
                "rem written by AgentLab.exe for each chat window\r\n" +
                "title Agent - " + target + "\r\n" +
                "\"" + Paths.Ssh + "\" -t agent-sandbox " + remote + "\r\n" +
                "if errorlevel 1 pause\r\n", Encoding.ASCII);
            try
            {
                Process.Start(new ProcessStartInfo("explorer.exe", "\"" + launcher + "\"") { UseShellExecute = true });
                Log(DateTime.Now.ToString("HH:mm:ss") + "  opened OpenCode window: " + remote);
            }
            catch (Exception e) { MessageBox.Show(this, "Could not open the terminal: " + e.Message, "AgentLab"); }
        }

        async void RefreshHistory()
        {
            if (historyRunning) return;
            if (last.Agent != "running" && last.Agent != "unknown") { historyStatus.Text = "agent VM is not running"; return; }
            historyRunning = true; historyLoadedOnce = true;
            refreshHistoryButton.Enabled = false;
            historyStatus.Text = "loading history from the agent VM...";
            var listTask = Task.Run(() => Cmd.Ssh("agent-sandbox", "agentlab-history list", 240000));
            var dirsTask = Task.Run(() => Cmd.Ssh("agent-sandbox", "agentlab-history dirs", 30000));
            var r = await listTask; var d = await dirsTask;
            historyRunning = false; refreshHistoryButton.Enabled = true;

            if (d.Code == 0)
            {
                try
                {
                    var dj = Json.Parse(d.Out);
                    var keep = projectBox.Text;
                    var seen = new HashSet<string>();
                    projectBox.Items.Clear();
                    foreach (var x in Json.List(Json.Get(dj, "recent")).Select(Json.Str)
                             .Concat(Json.List(Json.Get(dj, "work")).Select(n => "~/work/" + Json.Str(n))))
                    {
                        var a = Workspace.Resolve(x);
                        if (a != null && seen.Add(a)) projectBox.Items.Add(Workspace.Short(a));
                    }
                    projectBox.Text = keep;
                }
                catch { }
            }
            if (r.Code != 0) { historyStatus.Text = "could not load history: " + FirstLine(r.Err); return; }
            object parsed;
            try { parsed = Json.Parse(r.Out); }
            catch (Exception e) { historyStatus.Text = "history output was not valid JSON: " + e.Message; return; }

            sessions.BeginUpdate();
            sessions.Items.Clear();
            foreach (var o in Json.List(parsed))
            {
                var row = o as IDictionary<string, object>;
                if (row == null) continue;
                var dir = Json.Str(Json.Get(row, "directory"));
                var item = new ListViewItem(When(Json.Num(Json.Get(row, "updated"))));
                item.SubItems.Add(dir.StartsWith("/home/agent/") ? dir.Substring(12) : dir);
                item.SubItems.Add(Json.Str(Json.Get(row, "preview")));
                item.SubItems.Add(Json.Num(Json.Get(row, "messages")).ToString());
                item.SubItems.Add(Json.Str(Json.Get(row, "outcome")));
                item.Tag = row;
                sessions.Items.Add(item);
            }
            sessions.EndUpdate();
            if (sessions.Items.Count > 0) sessions.Items[0].Selected = true;   // newest chat
            historyStatus.Text = sessions.Items.Count + " chat" + (sessions.Items.Count == 1 ? "" : "s") + "  (updated " + DateTime.Now.ToString("HH:mm:ss") + ")";
        }

        static string FirstLine(string s)
        {
            s = (s ?? "").Trim();
            int i = s.IndexOf('\n');
            return i < 0 ? s : s.Substring(0, i);
        }

        static string When(long ms)
        {
            if (ms <= 0) return "";
            return DateTimeOffset.FromUnixTimeMilliseconds(ms).ToLocalTime().ToString("yyyy-MM-dd HH:mm");
        }

        async void ShowSelectedSession()
        {
            resumeButton.Enabled = saveButton.Enabled = deleteChatButton.Enabled = sessions.SelectedItems.Count > 0;
            if (sessions.SelectedItems.Count == 0) return;
            var row = (IDictionary<string, object>)sessions.SelectedItems[0].Tag;
            var id = Json.Str(Json.Get(row, "id"));
            if (!Safe.SessionId.IsMatch(id)) { transcript.Text = "(invalid session id)"; return; }
            transcript.Clear();
            Append("Loading " + id + " ...", Color.Gray, FontStyle.Italic);
            var r = await Task.Run(() => Cmd.Ssh("agent-sandbox", "agentlab-history show " + id, 120000));
            if (sessions.SelectedItems.Count == 0 || Json.Str(Json.Get((IDictionary<string, object>)sessions.SelectedItems[0].Tag, "id")) != id) return;
            transcript.Clear();
            if (r.Code != 0) { Append("Could not load this chat: " + FirstLine(r.Err), Color.Firebrick, FontStyle.Regular); return; }
            try { Render(Json.Parse(r.Out), row); }
            catch (Exception e) { Append("Could not display this chat: " + e.Message, Color.Firebrick, FontStyle.Regular); }
            transcript.SelectionStart = 0; transcript.ScrollToCaret();
        }

        void Append(string text, Color color, FontStyle style, float size = 0)
        {
            transcript.SelectionStart = transcript.TextLength;
            transcript.SelectionLength = 0;
            transcript.SelectionColor = color;
            transcript.SelectionFont = new Font(transcript.Font.FontFamily, size > 0 ? size : transcript.Font.Size, style);
            transcript.AppendText(text);
        }

        static string Clip(string s, int max)
        {
            if (s == null) return "";
            return s.Length <= max ? s : s.Substring(0, max) + "\n... (" + (s.Length - max) + " more characters)";
        }

        void Render(object export, IDictionary<string, object> row)
        {
            var info = Json.Get(export, "info");
            Append("Chat in ~/" + Json.Str(Json.Get(row, "directory")).Replace("/home/agent/", "") + "\n", Color.Black, FontStyle.Bold, 12f);
            Append("Started " + When(Json.Num(Json.Get(info, "time", "created"))) +
                   "   |   model " + Json.Str(Json.Get(row, "model")) +
                   "   |   tokens in " + Json.Num(Json.Get(info, "tokens", "input")).ToString("N0") +
                   " / out " + Json.Num(Json.Get(info, "tokens", "output")).ToString("N0") +
                   "   |   " + Json.Str(Json.Get(info, "outcome")) + "\n\n", Color.Gray, FontStyle.Regular, 9f);

            foreach (var m in Json.List(Json.Get(export, "messages")))
            {
                var type = Json.Str(Json.Get(m, "type"));
                var t = When(Json.Num(Json.Get(m, "time", "created")));
                if (type == "user")
                {
                    Append("You", Color.RoyalBlue, FontStyle.Bold);
                    Append("   " + t + "\n", Color.Gray, FontStyle.Regular, 8.5f);
                    Append(Json.Str(Json.Get(m, "text")).TrimEnd() + "\n\n", Color.Black, FontStyle.Regular);
                }
                else if (type == "assistant")
                {
                    Append("Agent", Color.SeaGreen, FontStyle.Bold);
                    Append("   " + t + "   " + Json.Str(Json.Get(m, "agent")) + "\n", Color.Gray, FontStyle.Regular, 8.5f);
                    foreach (var part in Json.List(Json.Get(m, "content")))
                    {
                        var pt = Json.Str(Json.Get(part, "type"));
                        if (pt == "text")
                            Append(Json.Str(Json.Get(part, "text")).TrimEnd() + "\n", Color.Black, FontStyle.Regular);
                        else if (pt == "reasoning")
                            Append("thinking: " + Clip(Json.Str(Json.Get(part, "text")).Trim(), 1500) + "\n", Color.Gray, FontStyle.Italic, 9f);
                        else if (pt == "tool")
                        {
                            var name = Json.Str(Json.Get(part, "name"));
                            var input = Json.Get(part, "state", "input");
                            string shown;
                            var cmd = Json.Get(input, "command");
                            var path = Json.Get(input, "path");
                            if (cmd != null) shown = "$ " + Json.Str(cmd);
                            else if (path != null) shown = Json.Str(path);
                            else shown = Clip(Json.Compact(input), 400);
                            Append("[" + name + "] " + shown + "   (" + Json.Str(Json.Get(part, "state", "status")) + ")\n", Color.DarkOrange, FontStyle.Bold, 9f);
                            var content = Json.Get(input, "content");
                            if (content != null) Append(Clip(Json.Str(content), 3000).TrimEnd() + "\n", Color.DimGray, FontStyle.Regular, 9f);
                            var outText = new StringBuilder();
                            foreach (var c in Json.List(Json.Get(part, "state", "content")))
                                if (Json.Str(Json.Get(c, "type")) == "text") outText.Append(Json.Str(Json.Get(c, "text")));
                            if (outText.Length > 0) Append(Clip(outText.ToString(), 3000).TrimEnd() + "\n", Color.FromArgb(60, 60, 60), FontStyle.Regular, 9f);
                        }
                    }
                    Append("\n", Color.Black, FontStyle.Regular);
                }
                else if (type == "synthetic")
                {
                    // e.g. a subagent's report: text wrapped in <subagent ...>...</subagent>
                    var src = Json.Str(Json.Get(m, "metadata", "source"));
                    var body = Regex.Replace(Json.Str(Json.Get(m, "text")), @"^\s*<[^>]*>\s*|\s*</[^>]*>\s*$", "");
                    Append((src == "subagent" ? "Subagent report (" + Json.Str(Json.Get(m, "metadata", "agent")) + ": " +
                            Json.Str(Json.Get(m, "description")) + ")" : "System note (" + src + ")"), Color.MediumPurple, FontStyle.Bold);
                    Append("   " + t + "\n", Color.Gray, FontStyle.Regular, 8.5f);
                    Append(Clip(body, 4000).TrimEnd() + "\n\n", Color.FromArgb(70, 50, 110), FontStyle.Regular, 9.5f);
                }
                else if (type == "idle")
                    Append("-- finished: " + Json.Str(Json.Get(m, "outcome")) + "   " + t + "\n\n", Color.Gray, FontStyle.Italic, 8.5f);
            }
        }

        async void DeleteSelectedChat()
        {
            if (sessions.SelectedItems.Count == 0) return;
            var row = (IDictionary<string, object>)sessions.SelectedItems[0].Tag;
            var id = Json.Str(Json.Get(row, "id"));
            if (!Safe.SessionId.IsMatch(id)) return;
            if (!Confirm("Delete this chat from the agent VM?\n\n\"" + Clip(Json.Str(Json.Get(row, "preview")), 120) + "\"\n\n" +
                         "Its messages and any subagent sessions are deleted. Files the agent created are NOT deleted. " +
                         "This cannot be undone.")) return;
            deleteChatButton.Enabled = false;
            var r = await Task.Run(() => Cmd.Ssh("agent-sandbox", "agentlab-history delete " + id, 120000));
            Log(DateTime.Now.ToString("HH:mm:ss") + "  " + (r.Code == 0 ? r.Out.Trim() : "could not delete chat " + id + ": " + FirstLine(r.Err + r.Out)));
            if (r.Code != 0) MessageBox.Show(this, "Could not delete the chat:\n" + FirstLine(r.Err + r.Out), "AgentLab");
            transcript.Clear();
            RefreshHistory();
        }

        // Delete logs: model logs on this PC, OpenCode logs (+ history cache) in the VM, optionally all chats.
        async void DeleteLogs()
        {
            if (actionRunning) return;
            var logDir = new DirectoryInfo(Paths.Logs);
            var hostFiles = logDir.Exists ? logDir.GetFiles("*.log").ToList() : new List<FileInfo>();
            bool modelRunning = last.Llama == "ready" || last.Llama == "loading";
            var inUse = hostFiles.Where(f => modelRunning && f.Name.Equals("llama-server.log", StringComparison.OrdinalIgnoreCase)).ToList();
            var deletable = hostFiles.Except(inUse).ToList();
            long hostBytes = deletable.Sum(f => RealLength(f));

            long vmChats = -1, vmLogBytes = -1, vmCacheBytes = 0;
            if (last.Agent == "running")
            {
                var s = await Task.Run(() => Cmd.Ssh("agent-sandbox", "agentlab-history sizes", 120000));
                try
                {
                    var j = Json.Parse(s.Out);
                    vmChats = Json.Num(Json.Get(j, "chats")); vmLogBytes = Json.Num(Json.Get(j, "logBytes")); vmCacheBytes = Json.Num(Json.Get(j, "cacheBytes"));
                }
                catch { }
            }

            using (var dlg = new Form())
            {
                dlg.Text = "Delete logs"; dlg.FormBorderStyle = FormBorderStyle.FixedDialog; dlg.MaximizeBox = dlg.MinimizeBox = false;
                dlg.StartPosition = FormStartPosition.CenterParent; dlg.Font = Font; dlg.AutoSize = true; dlg.AutoSizeMode = AutoSizeMode.GrowAndShrink;
                dlg.Padding = new Padding(12);
                var f = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, AutoSize = true, Dock = DockStyle.Fill, WrapContents = false };
                var cbHost = new CheckBox { AutoSize = true, Checked = deletable.Count > 0, Enabled = deletable.Count > 0,
                    Text = "Model logs on this PC (C:\\agentlab\\logs): " + deletable.Count + " file(s), " + Kb(hostBytes) };
                var hostNote = new Label { AutoSize = true, ForeColor = Color.Gray, Margin = new Padding(20, 0, 3, 8),
                    Text = inUse.Count > 0 ? "The current llama-server.log is in use and is kept. Stop the model first to delete it too." : "" };
                var cbVm = new CheckBox { AutoSize = true, Checked = vmLogBytes > 0, Enabled = vmLogBytes >= 0,
                    Text = vmLogBytes >= 0 ? "OpenCode logs in the agent VM: " + Kb(vmLogBytes + vmCacheBytes) + " (logs + this app's history cache)"
                                           : "OpenCode logs in the agent VM (agent VM not reachable)" };
                var cbChats = new CheckBox { AutoSize = true, Checked = false, Enabled = vmChats > 0, ForeColor = Color.Firebrick, Margin = new Padding(3, 12, 3, 3),
                    Text = vmChats >= 0 ? "ALSO delete ALL chat history in the agent VM (" + vmChats + " chat" + (vmChats == 1 ? "" : "s") + ")"
                                        : "ALSO delete ALL chat history (agent VM not reachable)" };
                var chatNote = new Label { AutoSize = true, ForeColor = Color.Gray, Margin = new Padding(20, 0, 3, 8),
                    Text = "Files the agent created in ~/work are not touched. To delete a single chat, use the Agent chats tab." };
                var buttons = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.LeftToRight, Margin = new Padding(0, 12, 0, 0) };
                var ok = new Button { Text = "Delete selected", AutoSize = true, MinimumSize = new Size(120, 30), DialogResult = DialogResult.OK };
                var cancel = new Button { Text = "Cancel", AutoSize = true, MinimumSize = new Size(90, 30), DialogResult = DialogResult.Cancel };
                buttons.Controls.Add(ok); buttons.Controls.Add(cancel);
                f.Controls.AddRange(new Control[] { cbHost, hostNote, cbVm, cbChats, chatNote, buttons });
                dlg.Controls.Add(f);
                dlg.AcceptButton = ok; dlg.CancelButton = cancel;
                if (dlg.ShowDialog(this) != DialogResult.OK) return;
                if (!cbHost.Checked && !cbVm.Checked && !cbChats.Checked) return;
                if (cbChats.Checked && !Confirm("Delete ALL " + vmChats + " chats in the agent VM?\n\nThis cannot be undone.")) return;

                actionRunning = true; SetActionsEnabled(false); tabs.SelectedIndex = 0;
                Log(""); Log("=== " + DateTime.Now.ToString("HH:mm:ss") + "  Delete logs ===");
                bool doHost = cbHost.Checked, doVm = cbVm.Checked, doChats = cbChats.Checked;
                await Task.Run(() =>
                {
                    if (doHost)
                    {
                        int n = 0;
                        foreach (var file in deletable)
                        {
                            try { file.Delete(); n++; }
                            catch (Exception e) { Log("  kept " + file.Name + ": " + e.Message); }
                        }
                        Log("deleted " + n + " model log file(s) on this PC");
                    }
                    if (doChats)
                    {
                        var r = Cmd.Ssh("agent-sandbox", "agentlab-history delete-all", 600000);
                        var lines = r.Out.Trim().Split('\n');
                        Log(r.Code == 0 ? lines[lines.Length - 1].Trim() : "could not delete all chats: " + FirstLine(r.Err + r.Out));
                    }
                    if (doVm)
                    {
                        var r = Cmd.Ssh("agent-sandbox", "agentlab-history clear-logs", 120000);
                        Log(r.Code == 0 ? r.Out.Trim() : "could not clear the VM logs: " + FirstLine(r.Err + r.Out));
                    }
                });
                Log("=== Delete logs finished ===");
                actionRunning = false; SetActionsEnabled(true);
                if (doChats || doVm) { transcript.Clear(); historyLoadedOnce = false; sessions.Items.Clear(); }
            }
        }

        // A file a process holds open can show a stale size in the directory listing; open it to read the real one.
        static long RealLength(FileInfo f)
        {
            try { using (var s = new FileStream(f.FullName, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) return s.Length; }
            catch { return f.Length; }
        }

        static string Kb(long b) { return b < 1024 * 1024 ? (b / 1024.0).ToString("N0") + " KB" : (b / 1048576.0).ToString("N1") + " MB"; }

        void SaveTranscript()
        {
            if (sessions.SelectedItems.Count == 0) return;
            var id = Json.Str(Json.Get((IDictionary<string, object>)sessions.SelectedItems[0].Tag, "id"));
            using (var dlg = new SaveFileDialog { Filter = "Text file (*.txt)|*.txt", FileName = (Safe.SessionId.IsMatch(id) ? id : "chat") + ".txt" })
            {
                if (dlg.ShowDialog(this) == DialogResult.OK) File.WriteAllText(dlg.FileName, transcript.Text, Encoding.UTF8);
            }
        }
    }
}
