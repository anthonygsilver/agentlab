// Workspace.cs - choosing the folder in the agent VM that a new OpenCode chat works in.
// Folder lists come from the VM (agentlab-history dirs, which refuses anything outside /home/agent) and are untrusted:
// every name is checked against Safe.AgentDir before it is shown or put on a command line.
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace AgentLab
{
    static class Workspace
    {
        public const string Home = "/home/agent";
        public const string Default = "~/work/scratch";
        static readonly Regex Segment = new Regex(@"^[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}$");   // no leading dot: no ., .., hidden

        // "~/x", "/home/agent/x", "work/x" or a bare project name "x" (= ~/work/x)  ->  "/home/agent/x", or null if not allowed.
        public static string Resolve(string s)
        {
            s = (s ?? "").Trim().Replace('\\', '/');
            while (s.Length > 1 && s.EndsWith("/")) s = s.Substring(0, s.Length - 1);
            string abs;
            if (s.Length == 0) s = Default;
            if (s == "~") abs = Home;
            else if (s.StartsWith("~/")) abs = Home + s.Substring(1);
            else if (s.StartsWith("/")) abs = s;
            else if (Safe.Project.IsMatch(s)) abs = Home + "/work/" + s;
            else abs = Home + "/" + s;
            if (!Safe.AgentDir.IsMatch(abs)) return null;
            var rest = abs.Substring(Home.Length).Split(new[] { '/' }, StringSplitOptions.RemoveEmptyEntries);
            if (rest.Any(x => !Segment.IsMatch(x))) return null;
            return abs;
        }

        public static string Short(string abs) { return abs == Home ? "~" : abs.StartsWith(Home + "/") ? "~" + abs.Substring(Home.Length) : abs; }
    }

    class WorkspaceDialog : Form
    {
        public string Chosen;                       // absolute path, valid per Workspace.Resolve
        readonly TextBox pathBox = new TextBox();
        readonly ListBox recent = new ListBox(), folders = new ListBox();
        readonly Label where = new Label(), state = new Label();
        readonly TextBox newName = new TextBox();
        string current = Workspace.Home;
        bool loading;

        public WorkspaceDialog(string start)
        {
            Text = "Workspace for the new chat"; Font = new Font("Segoe UI", 9.5f); Size = new Size(860, 560); MinimumSize = new Size(700, 420);
            StartPosition = FormStartPosition.CenterParent; MinimizeBox = false; ShowIcon = false;

            var top = new TableLayoutPanel { Dock = DockStyle.Top, Height = 64, ColumnCount = 1, Padding = new Padding(8, 8, 8, 0) };
            top.Controls.Add(new Label { Text = "OpenCode will work in this folder of the agent VM (created if it doesn't exist; must be inside /home/agent):", AutoSize = true });
            pathBox.Dock = DockStyle.Top; pathBox.Font = new Font("Consolas", 10f);
            top.Controls.Add(pathBox);

            var split = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Vertical, Padding = new Padding(8) };
            Shown += delegate { split.SplitterDistance = split.Width * 40 / 100; };
            var rg = new GroupBox { Text = "Recent workspaces and ~/work projects", Dock = DockStyle.Fill, Padding = new Padding(6) };
            recent.Dock = DockStyle.Fill; recent.IntegralHeight = false;
            recent.SelectedIndexChanged += delegate { if (recent.SelectedItem != null) pathBox.Text = (string)recent.SelectedItem; };
            recent.DoubleClick += delegate { if (recent.SelectedItem != null) Accept(); };
            rg.Controls.Add(recent);
            split.Panel1.Controls.Add(rg);

            var fg = new GroupBox { Text = "Browse", Dock = DockStyle.Fill, Padding = new Padding(6) };
            var nav = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, WrapContents = false };
            var up = new Button { Text = "Up", AutoSize = true, MinimumSize = new Size(60, 28) };
            up.Click += delegate { if (current != Workspace.Home) Browse(current.Substring(0, current.LastIndexOf('/'))); };
            var homeB = new Button { Text = "~", AutoSize = true, MinimumSize = new Size(40, 28) };
            homeB.Click += delegate { Browse(Workspace.Home); };
            where.AutoSize = true; where.Margin = new Padding(8, 8, 3, 3); where.Font = new Font("Consolas", 9.5f);
            nav.Controls.Add(up); nav.Controls.Add(homeB); nav.Controls.Add(where);
            folders.Dock = DockStyle.Fill; folders.IntegralHeight = false;
            folders.SelectedIndexChanged += delegate { if (folders.SelectedItem != null) pathBox.Text = Workspace.Short(Join(current, (string)folders.SelectedItem)); };
            folders.DoubleClick += delegate { if (folders.SelectedItem != null) Browse(Join(current, (string)folders.SelectedItem)); };
            var mk = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, WrapContents = false };
            mk.Controls.Add(new Label { Text = "New folder here:", AutoSize = true, Margin = new Padding(3, 8, 3, 3) });
            newName.Width = 200; mk.Controls.Add(newName);
            var mkB = new Button { Text = "Use new folder", AutoSize = true, MinimumSize = new Size(110, 28) };
            mkB.Click += delegate
            {
                var n = newName.Text.Trim();
                var p = Workspace.Resolve(Join(current, n));
                if (n.Length == 0 || n.Contains("/") || p == null) { MessageBox.Show(this, "Folder names: letters, digits, '.', '_' and '-' (not starting with '.').", "AgentLab"); return; }
                pathBox.Text = Workspace.Short(p);
            };
            mk.Controls.Add(mkB);
            fg.Controls.Add(folders); fg.Controls.Add(mk); fg.Controls.Add(nav);
            split.Panel2.Controls.Add(fg);

            var bottom = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(8) };
            var cancel = new Button { Text = "Cancel", DialogResult = DialogResult.Cancel, AutoSize = true, MinimumSize = new Size(90, 32) };
            var ok = new Button { Text = "Open OpenCode here", AutoSize = true, MinimumSize = new Size(160, 32) };
            ok.Click += delegate { Accept(); };
            state.AutoSize = true; state.ForeColor = Color.Gray; state.Margin = new Padding(3, 9, 20, 3);
            bottom.Controls.Add(cancel); bottom.Controls.Add(ok); bottom.Controls.Add(state);

            Controls.Add(split); Controls.Add(top); Controls.Add(bottom);
            AcceptButton = ok; CancelButton = cancel;

            var s = Workspace.Resolve(start) ?? Workspace.Resolve(Workspace.Default);
            pathBox.Text = Workspace.Short(s);
            var parent = s.Substring(0, s.LastIndexOf('/'));
            Shown += delegate { Browse(parent.Length >= Workspace.Home.Length ? parent : Workspace.Home); };
        }

        static string Join(string dir, string name) { return dir.TrimEnd('/') + "/" + name; }

        async void Browse(string abs)
        {
            if (loading) return;
            var p = Workspace.Resolve(abs);
            if (p == null) return;
            loading = true; state.Text = "reading folders in the VM...";
            var r = await Task.Run(() => Cmd.Ssh("agent-sandbox", "agentlab-history dirs " + p, 30000));
            loading = false;
            if (IsDisposed) return;
            if (r.Code != 0)
            {
                state.Text = "";
                // a folder that doesn't exist yet is fine to type in; just can't browse into it
                MessageBox.Show(this, "Could not list " + Workspace.Short(p) + ": " + (r.Err + r.Out).Trim(), "AgentLab");
                return;
            }
            object d;
            try { d = Json.Parse(r.Out); } catch { state.Text = "bad answer from the VM"; return; }
            var path = Json.Str(Json.Get(d, "path"));
            if (Workspace.Resolve(path) != path) { state.Text = "bad answer from the VM"; return; }
            current = path; where.Text = Workspace.Short(current);
            folders.BeginUpdate(); folders.Items.Clear();
            foreach (var n in Json.List(Json.Get(d, "dirs")).Select(Json.Str))
                if (Workspace.Resolve(Join(current, n)) != null && !n.Contains("/")) folders.Items.Add(n);
            folders.EndUpdate();
            if (recent.Items.Count == 0)
            {
                var seen = new HashSet<string>();
                foreach (var x in Json.List(Json.Get(d, "recent")).Select(Json.Str))
                {
                    var a = Workspace.Resolve(x); if (a != null && seen.Add(a)) recent.Items.Add(Workspace.Short(a));
                }
                foreach (var n in Json.List(Json.Get(d, "work")).Select(Json.Str))
                {
                    var a = Workspace.Resolve("~/work/" + n); if (a != null && seen.Add(a)) recent.Items.Add(Workspace.Short(a));
                }
            }
            state.Text = folders.Items.Count + " folder(s)";
        }

        void Accept()
        {
            var p = Workspace.Resolve(pathBox.Text);
            if (p == null)
            {
                MessageBox.Show(this, "Use a folder inside /home/agent, e.g. ~/work/myproject. Folder names: letters, digits, '.', '_' and '-' (not starting with '.').", "AgentLab");
                return;
            }
            Chosen = p; DialogResult = DialogResult.OK; Close();
        }
    }
}
