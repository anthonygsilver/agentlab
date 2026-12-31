// ModelsPanel.cs - the "Models" tab of AgentLab: what llama-server can serve, and adding/removing models.
// Everything goes through C:\agentlab\scripts\llama-models.ps1 (models.json -> llama-models.ini -> router reload ->
// OpenCode's model list in the VM). This file never reads the API key; the script does.
// Values typed here are validated against the same patterns the script uses before they go on its command line.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace AgentLab
{
    static class ModelRules
    {
        public static readonly Regex HfId = new Regex(@"^[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}:[A-Za-z0-9][A-Za-z0-9._-]{0,63}$");
        public static readonly Regex Key = new Regex(@"^[a-z0-9][a-z0-9._-]{0,63}$");
        public static readonly Regex Name = new Regex(@"^[A-Za-z0-9 ._:()+/-]{1,80}$");
        public static readonly Regex FilePath = new Regex(@"^[A-Za-z]:\\[^\r\n;#\[\]""=<>|?*]{1,400}(\.gguf|\\blobs\\sha256-[0-9a-f]{64})$", RegexOptions.IgnoreCase);
        public static readonly Regex Num = new Regex(@"^-?[0-9]+(\.[0-9]+)?$");

        public static string KeyFrom(string s)
        {
            var k = Regex.Replace(s.ToLowerInvariant(), "[^a-z0-9._-]+", "-").Trim('-', '.', '_');
            return k.Length > 64 ? k.Substring(0, 64) : k;
        }
        public static string NameFrom(string s)
        {
            var n = Regex.Replace(Regex.Replace(s, @"[^A-Za-z0-9 ._:()+/-]", " "), @"\s+", " ").Trim();
            return n.Length > 80 ? n.Substring(0, 80) : n;
        }
        // same defaults as llama-models.ps1
        public static string BaseFromHf(string id) { return Regex.Replace(Regex.Replace(id, "^[^/]+/", ""), "-GGUF", "", RegexOptions.IgnoreCase).Replace(':', '-'); }
        public static string BaseFromFile(string path) { return Regex.Replace(Path.GetFileNameWithoutExtension(path), @"-00001-of-\d{5}$", ""); }
    }

    static class ModelScript
    {
        const string Script = "llama-models.ps1";

        // Runs llama-models.ps1 hidden. Each output line goes to onLine (if given); returns exit code and stdout.
        public static CmdResult Run(string args, Action<string> onLine, int timeoutMs)
        {
            var psi = new ProcessStartInfo(Paths.PowerShell,
                "-NoProfile -ExecutionPolicy Bypass -File \"" + Path.Combine(Paths.Scripts, Script) + "\" " + args);
            psi.UseShellExecute = false; psi.CreateNoWindow = true;
            psi.RedirectStandardOutput = true; psi.RedirectStandardError = true; psi.RedirectStandardInput = true;
            var res = new CmdResult();
            var so = new StringBuilder(); var se = new StringBuilder();
            try
            {
                using (var p = new Process { StartInfo = psi })
                {
                    p.OutputDataReceived += (s, e) => { if (e.Data == null) return; lock (so) so.AppendLine(e.Data); if (onLine != null) onLine(e.Data); };
                    p.ErrorDataReceived += (s, e) => { if (e.Data == null) return; lock (se) se.AppendLine(e.Data); if (onLine != null) onLine(e.Data); };
                    p.Start();
                    p.StandardInput.Close();
                    p.BeginOutputReadLine(); p.BeginErrorReadLine();
                    if (!p.WaitForExit(timeoutMs)) { try { p.Kill(); } catch { } res.Code = -1; res.Err = "timed out"; return res; }
                    p.WaitForExit();
                    res.Code = p.ExitCode;
                }
            }
            catch (Exception e) { res.Code = -1; res.Err = e.Message; return res; }
            res.Out = so.ToString(); res.Err = se.ToString();
            return res;
        }

        public static string Q(string s) { return "\"" + s + "\""; }   // only for values already checked by ModelRules
    }

    class ModelsPanel : UserControl
    {
        readonly Action<string> mainLog;
        readonly ListView list = new ListView();
        readonly TextBox output = new TextBox();
        readonly Label status = new Label();
        readonly Timer poll = new Timer();
        readonly List<Button> buttons = new List<Button>();
        Button loadB, unloadB, defaultB, removeB;
        bool busy, listing;
        public bool Loaded;

        public ModelsPanel(Action<string> mainLog)
        {
            this.mainLog = mainLog;
            Dock = DockStyle.Fill;
            Padding = new Padding(6);

            var top = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, WrapContents = true };
            top.Controls.Add(Btn("Refresh", delegate { Reload(); }));
            top.Controls.Add(Btn("Add from Hugging Face...", delegate { AddHf(); }));
            top.Controls.Add(Btn("Add a file from this PC...", delegate { AddFile(null, null); }));
            top.Controls.Add(Btn("Find models on this PC...", delegate { FindLocal(); }));
            loadB = Btn("Load now", delegate { LoadSelected(); }); loadB.Margin = new Padding(30, 3, 3, 3); top.Controls.Add(loadB);
            unloadB = Btn("Unload", delegate { Simple("unload"); }); top.Controls.Add(unloadB);
            defaultB = Btn("Make default", delegate { Simple("default"); }); top.Controls.Add(defaultB);
            removeB = Btn("Remove...", delegate { RemoveSelected(); }); top.Controls.Add(removeB);
            var openJson = Btn("models.json", delegate { try { Process.Start("notepad.exe", "\"" + Path.Combine(Paths.Root, "models.json") + "\""); } catch { } });
            openJson.Margin = new Padding(30, 3, 3, 3); top.Controls.Add(openJson);

            var hint = new Label
            {
                Dock = DockStyle.Top, AutoSize = false, Height = 40, ForeColor = Color.DimGray, Padding = new Padding(4, 4, 4, 0),
                Text = "One model fits on the GPU at a time. OpenCode starts new chats with the default (*) model; switch inside a chat " +
                       "with /models - the first request to another model swaps it in (about a minute), which interrupts a reply another chat is waiting for."
            };

            list.View = View.Details; list.FullRowSelect = true; list.HideSelection = false; list.MultiSelect = false; list.Dock = DockStyle.Fill;
            list.Columns.Add("", 24); list.Columns.Add("Key (name in OpenCode)", 190); list.Columns.Add("Name", 230);
            list.Columns.Add("Status", 150); list.Columns.Add("Context", 70); list.Columns.Add("Source", 420);
            list.SelectedIndexChanged += delegate { UpdateButtons(); };

            var outBox = new GroupBox { Text = "Output", Dock = DockStyle.Bottom, Height = 200, Padding = new Padding(6) };
            output.Multiline = true; output.ReadOnly = true; output.ScrollBars = ScrollBars.Both; output.WordWrap = false;
            output.Dock = DockStyle.Fill; output.Font = new Font("Consolas", 9f); output.BackColor = Color.FromArgb(250, 250, 250);
            outBox.Controls.Add(output);
            status.Dock = DockStyle.Bottom; status.Height = 22; status.ForeColor = Color.Gray; status.Padding = new Padding(4, 4, 0, 0);

            Controls.Add(list); Controls.Add(hint); Controls.Add(top); Controls.Add(status); Controls.Add(outBox);
            poll.Interval = 5000;
            poll.Tick += delegate { if (!listing) Reload(); };
            UpdateButtons();
        }

        Button Btn(string text, EventHandler h)
        {
            var b = new Button { Text = text, AutoSize = true, MinimumSize = new Size(90, 30), Margin = new Padding(3) };
            b.Click += h; buttons.Add(b); return b;
        }

        void Out(string line)
        {
            if (IsDisposed) return;
            if (InvokeRequired) { BeginInvoke(new Action<string>(Out), line); return; }
            if (output.TextLength > 1000000) output.Clear();
            output.AppendText(line + Environment.NewLine);
        }

        IDictionary<string, object> Selected()
        {
            return list.SelectedItems.Count == 0 ? null : list.SelectedItems[0].Tag as IDictionary<string, object>;
        }

        void UpdateButtons()
        {
            var s = Selected();
            foreach (var b in buttons) b.Enabled = !busy;
            loadB.Enabled = unloadB.Enabled = defaultB.Enabled = removeB.Enabled = !busy && s != null;
        }

        public async void Reload()
        {
            if (listing) return;
            listing = true; Loaded = true;
            if (list.Items.Count == 0) status.Text = "reading the model list...";
            var r = await Task.Run(() => ModelScript.Run("-Action list -Json", null, 60000));
            listing = false;
            if (IsDisposed) return;
            if (r.Code != 0) { status.Text = "could not read the model list: " + FirstLine(r.Err + r.Out); return; }
            object parsed;
            try { parsed = Json.Parse(r.Out.Trim()); }
            catch (Exception e) { status.Text = "model list was not valid JSON: " + e.Message; return; }

            var keep = Selected() == null ? null : Json.Str(Selected()["key"]);
            bool active = false;
            list.BeginUpdate(); list.Items.Clear();
            foreach (var o in Json.List(Json.Get(parsed, "models")))
            {
                var m = o as IDictionary<string, object>; if (m == null) continue;
                var st = Json.Str(Json.Get(m, "status"));
                var prog = Json.Str(Json.Get(m, "progress"));
                if (st == "downloading" || st == "loading") active = true;
                var it = new ListViewItem(Json.Get(m, "default") is bool && (bool)Json.Get(m, "default") ? "*" : "");
                it.SubItems.Add(Json.Str(Json.Get(m, "key")));
                it.SubItems.Add(Json.Str(Json.Get(m, "name")));
                it.SubItems.Add(Friendly(st) + (prog.Length > 0 ? " " + prog : "") + (Json.Get(m, "failed") is bool && (bool)Json.Get(m, "failed") ? " (last load failed)" : ""));
                it.SubItems.Add((Json.Num(Json.Get(m, "context")) / 1024) + "k");
                it.SubItems.Add(Json.Str(Json.Get(m, "source")));
                it.Tag = m;
                if (st == "loaded") it.Font = new Font(list.Font, FontStyle.Bold);
                list.Items.Add(it);
                if (keep != null && Json.Str(m["key"]) == keep) it.Selected = true;
            }
            list.EndUpdate();
            var err = Json.Str(Json.Get(parsed, "serverError"));
            status.Text = (err.Length > 0 ? "llama-server: " + FirstLine(err) + "   " : "") + "updated " + DateTime.Now.ToString("HH:mm:ss");
            if (active || busy) poll.Start(); else poll.Stop();
            UpdateButtons();
        }

        static string Friendly(string st)
        {
            switch (st)
            {
                case "loaded": return "loaded (on the GPU)";
                case "unloaded": return "ready";
                case "loading": return "loading...";
                case "sleeping": return "sleeping";
                case "downloading": return "downloading";
                case "incomplete": return "download incomplete";
                default: return st;
            }
        }

        static string FirstLine(string s)
        {
            var l = (s ?? "").Split('\n').Select(x => x.Trim()).FirstOrDefault(x => x.Length > 0);
            return l ?? "";
        }

        // Run a llama-models.ps1 action with output streamed into the Output box, then refresh the list.
        async void RunAction(string title, string args)
        {
            if (busy) return;
            busy = true; UpdateButtons(); poll.Start();
            Out(""); Out("=== " + DateTime.Now.ToString("HH:mm:ss") + "  " + title + " ===");
            mainLog(DateTime.Now.ToString("HH:mm:ss") + "  Models: " + title);
            var r = await Task.Run(() => ModelScript.Run(args, Out, 8 * 3600 * 1000));
            Out("=== " + title + (r.Code == 0 ? " finished OK" : " FAILED (exit code " + r.Code + ")") + " ===");
            busy = false; UpdateButtons();
            Reload();
        }

        string SelKey()
        {
            var s = Selected(); if (s == null) return null;
            var k = Json.Str(s["key"]);
            return ModelRules.Key.IsMatch(k) ? k : null;
        }

        void Simple(string action)
        {
            var k = SelKey(); if (k == null) return;
            RunAction(action + " " + k, "-Action " + action + " -Key " + k);
        }

        void LoadSelected()
        {
            var k = SelKey(); if (k == null) return;
            if (MessageBox.Show(this, "Load " + k + " now?\n\nIt replaces the model that is on the GPU now (only one fits). If an OpenCode chat is " +
                "waiting for a reply right now, that reply fails. Loading takes about a minute.", "AgentLab", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
            RunAction("load " + k, "-Action load -Key " + k);
        }

        void RemoveSelected()
        {
            var s = Selected(); var k = SelKey(); if (k == null) return;
            if (s.ContainsKey("default") && s["default"] is bool && (bool)s["default"])
            {
                MessageBox.Show(this, k + " is the default model. Make another model the default first.", "AgentLab"); return;
            }
            bool local = s.ContainsKey("local") && s["local"] is bool && (bool)s["local"];
            if (local)
            {
                if (MessageBox.Show(this, "Remove " + k + " from AgentLab and OpenCode?\n\nYour file is not touched:\n" + Json.Str(s["source"]),
                    "AgentLab", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
                RunAction("remove " + k, "-Action remove -Key " + k);
                return;
            }
            var a = MessageBox.Show(this, "Remove " + k + " from AgentLab and OpenCode?\n\nAlso DELETE its downloaded files from this PC?\n\n" +
                "Yes = remove and delete the files (cannot be undone)\nNo = remove from the list, keep the files\nCancel = do nothing",
                "AgentLab", MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question);
            if (a == DialogResult.Cancel) return;
            RunAction("remove " + k, "-Action remove -Key " + k + (a == DialogResult.Yes ? " -DeleteFiles" : ""));
        }

        void AddHf()
        {
            using (var d = new AddModelDialog(null, null))
                if (d.ShowDialog(this) == DialogResult.OK) RunAction("add " + d.Source, d.ScriptArgs);
        }

        void AddFile(string path, string label)
        {
            if (path == null)
            {
                using (var ofd = new OpenFileDialog { Title = "Choose a GGUF model file", Filter = "GGUF models (*.gguf)|*.gguf|All files (*.*)|*.*", CheckFileExists = true })
                {
                    if (ofd.ShowDialog(this) != DialogResult.OK) return;
                    path = ofd.FileName;
                }
            }
            if (!ModelRules.FilePath.IsMatch(path))
            {
                MessageBox.Show(this, "AgentLab can't use this path (it must be a .gguf file on a local drive, without ; # [ ] = \" in the path):\n" + path, "AgentLab");
                return;
            }
            using (var d = new AddModelDialog(path, label))
                if (d.ShowDialog(this) == DialogResult.OK) RunAction("add " + d.Source, d.ScriptArgs);
        }

        async void FindLocal()
        {
            if (busy) return;
            busy = true; UpdateButtons();
            status.Text = "searching every drive for .gguf files (and Ollama's store) - this can take a few minutes...";
            var r = await Task.Run(() => ModelScript.Run("-Action scan -Json", null, 30 * 60 * 1000));
            busy = false; UpdateButtons(); status.Text = "";
            if (r.Code != 0) { MessageBox.Show(this, "The search failed: " + FirstLine(r.Err + r.Out), "AgentLab"); return; }
            object parsed;
            try { parsed = Json.Parse(r.Out.Trim()); } catch (Exception e) { MessageBox.Show(this, "Search output was not valid JSON: " + e.Message, "AgentLab"); return; }
            var found = Json.List(parsed).OfType<IDictionary<string, object>>().ToList();
            using (var d = new FoundModelsDialog(found))
            {
                if (d.ShowDialog(this) != DialogResult.OK || d.Chosen == null) return;
                AddFile(Json.Str(d.Chosen["path"]), Json.Str(d.Chosen["label"]));
            }
        }
    }

    class FoundModelsDialog : Form
    {
        public IDictionary<string, object> Chosen;

        public FoundModelsDialog(List<IDictionary<string, object>> found)
        {
            Text = "Models found on this PC"; Font = new Font("Segoe UI", 9.5f); Size = new Size(1000, 520);
            StartPosition = FormStartPosition.CenterParent; MinimizeBox = false; ShowIcon = false;
            var info = new Label
            {
                Dock = DockStyle.Top, Height = 44, Padding = new Padding(8, 8, 8, 0),
                Text = found.Count == 0 ? "No .gguf files (50 MB or larger) were found on this PC's drives, and no Ollama models."
                     : "Pick one and click Add. The file stays where it is; llama-server reads it from there. Shards after -00001-of- " +
                       "and vision projectors (mmproj) are hidden. Safetensors models (e.g. in the Hugging Face cache) can't be used directly."
            };
            var lv = new ListView { View = View.Details, FullRowSelect = true, MultiSelect = false, HideSelection = false, Dock = DockStyle.Fill };
            lv.Columns.Add("Added", 60); lv.Columns.Add("GB", 60); lv.Columns.Add("Model", 280); lv.Columns.Add("Path", 560);
            foreach (var f in found)
            {
                bool added = f.ContainsKey("added") && f["added"] is bool && (bool)f["added"];
                var it = new ListViewItem(added ? "yes" : "");
                it.SubItems.Add(Convert.ToString(f.ContainsKey("gb") ? f["gb"] : ""));
                it.SubItems.Add(Json.Str(f.ContainsKey("label") ? f["label"] : ""));
                it.SubItems.Add(Json.Str(f.ContainsKey("path") ? f["path"] : ""));
                if (added) it.ForeColor = Color.Gray;
                it.Tag = f; lv.Items.Add(it);
            }
            var bottom = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(6) };
            var cancel = new Button { Text = "Close", DialogResult = DialogResult.Cancel, AutoSize = true, MinimumSize = new Size(90, 30) };
            var add = new Button { Text = "Add...", AutoSize = true, MinimumSize = new Size(90, 30), Enabled = false };
            add.Click += delegate
            {
                if (lv.SelectedItems.Count == 0) return;
                Chosen = (IDictionary<string, object>)lv.SelectedItems[0].Tag; DialogResult = DialogResult.OK; Close();
            };
            lv.SelectedIndexChanged += delegate { add.Enabled = lv.SelectedItems.Count > 0; };
            lv.DoubleClick += delegate { add.PerformClick(); };
            bottom.Controls.Add(cancel); bottom.Controls.Add(add);
            Controls.Add(lv); Controls.Add(info); Controls.Add(bottom);
            CancelButton = cancel;
        }
    }

    // Options for a new model; produces the llama-models.ps1 arguments.
    class AddModelDialog : Form
    {
        public string Source, ScriptArgs;
        readonly bool isFile;
        readonly TextBox src = new TextBox(), key = new TextBox(), name = new TextBox();
        readonly TextBox temp = new TextBox(), topP = new TextBox(), topK = new TextBox(), minP = new TextBox();
        readonly NumericUpDown ctx = new NumericUpDown(), outp = new NumericUpDown(), moe = new NumericUpDown();
        readonly CheckBox moeOn = new CheckBox();
        bool keyEdited, nameEdited, outEdited, settingAuto;

        public AddModelDialog(string filePath, string label)
        {
            isFile = filePath != null;
            Text = isFile ? "Add a model file from this PC" : "Add a model from Hugging Face";
            Font = new Font("Segoe UI", 9.5f); FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; MinimizeBox = false; ShowIcon = false;
            StartPosition = FormStartPosition.CenterParent; AutoSize = true; AutoSizeMode = AutoSizeMode.GrowAndShrink; Padding = new Padding(12);

            var t = new TableLayoutPanel { ColumnCount = 2, AutoSize = true, Dock = DockStyle.Fill };
            t.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize)); t.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 520));
            int row = 0;
            Action<string, Control, string> add = (lbl, c, help) =>
            {
                t.Controls.Add(new Label { Text = lbl, AutoSize = true, Margin = new Padding(3, 8, 12, 3) }, 0, row);
                c.Dock = DockStyle.Top; t.Controls.Add(c, 1, row); row++;
                if (help != null) { t.Controls.Add(new Label { Text = help, AutoSize = true, MaximumSize = new Size(520, 0), ForeColor = Color.DimGray, Margin = new Padding(3, 0, 3, 8) }, 1, row); row++; }
            };

            if (isFile)
            {
                src.Text = filePath; src.ReadOnly = true;
                add("File", src, "Used where it is; AgentLab never moves, changes or deletes it.");
            }
            else
            {
                add("Repo:quant", src, "From huggingface.co, a GGUF repo plus the quant, e.g. unsloth/gemma-4-12b-it-GGUF:Q4_K_M " +
                    "(the quant is the part of the file name like Q4_K_M or UD-Q4_K_XL). llama-server downloads it (plus a vision projector " +
                    "if the repo has one). Model files are untrusted data from the internet: prefer well-known uploaders.");
            }
            add("Key", key, "The model's name in OpenCode (llama/<key>) and the API. Lowercase letters, digits, . _ -");
            add("Display name", name, null);
            ctx.Minimum = 2048; ctx.Maximum = 1048576; ctx.Increment = 4096; ctx.Value = 32768; ctx.ThousandsSeparator = true;
            add("Context (tokens)", ctx, "More context needs more GPU memory. 32k is a safe start on the 12 GB card; Qwen uses 128k.");
            outp.Minimum = 256; outp.Maximum = 1048576; outp.Increment = 1024; outp.Value = 8192; outp.ThousandsSeparator = true;
            add("Max reply (tokens)", outp, "OpenCode's output limit for this model (must not exceed the context).");
            var moeRow = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0) };
            moeOn.Text = "Keep the experts of the first N layers on the CPU (MoE models):"; moeOn.AutoSize = true; moeOn.Margin = new Padding(3, 6, 3, 3);
            moe.Minimum = 0; moe.Maximum = 200; moe.Value = 20; moe.Width = 70; moe.Enabled = false;
            moeOn.CheckedChanged += delegate { moe.Enabled = moeOn.Checked; };
            moeRow.Controls.Add(moeOn); moeRow.Controls.Add(moe);
            add("GPU", moeRow, "Leave unticked and llama.cpp fits the model to the GPU by itself. Tick it only for big MoE models " +
                "that don't fit (Qwen3.6-35B-A3B uses 30).");
            var samp = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0) };
            foreach (var p in new[] { Tuple.Create("temp", temp), Tuple.Create("top-p", topP), Tuple.Create("top-k", topK), Tuple.Create("min-p", minP) })
            {
                samp.Controls.Add(new Label { Text = p.Item1, AutoSize = true, Margin = new Padding(3, 7, 3, 3) });
                p.Item2.Width = 60; samp.Controls.Add(p.Item2);
            }
            add("Sampling", samp, "Blank = the model's own defaults. Use the values the model card recommends.");

            var buttons = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.RightToLeft, Dock = DockStyle.Fill, Margin = new Padding(0, 10, 0, 0) };
            var cancel = new Button { Text = "Cancel", DialogResult = DialogResult.Cancel, AutoSize = true, MinimumSize = new Size(90, 30) };
            var ok = new Button { Text = isFile ? "Add" : "Download and add", AutoSize = true, MinimumSize = new Size(140, 30) };
            ok.Click += delegate { Submit(); };
            buttons.Controls.Add(cancel); buttons.Controls.Add(ok);
            t.Controls.Add(buttons, 1, row);
            Controls.Add(t);
            AcceptButton = ok; CancelButton = cancel;

            key.TextChanged += delegate { if (!settingAuto) keyEdited = true; };
            name.TextChanged += delegate { if (!settingAuto) nameEdited = true; };
            outp.ValueChanged += delegate { if (!settingAuto) outEdited = true; };
            ctx.ValueChanged += delegate { if (!outEdited) { settingAuto = true; outp.Value = Math.Max(256, Math.Min(32768, (int)ctx.Value / 4)); settingAuto = false; } };
            src.TextChanged += delegate { Suggest(null); };
            Suggest(label);
        }

        void Suggest(string label)
        {
            var s = src.Text.Trim(); string b;
            if (isFile) b = (label != null && label.StartsWith("ollama:")) ? "ollama-" + label.Substring(7).Trim() : ModelRules.BaseFromFile(s);
            else if (ModelRules.HfId.IsMatch(s)) b = ModelRules.BaseFromHf(s);
            else return;
            settingAuto = true;
            if (!keyEdited) key.Text = ModelRules.KeyFrom(b);
            if (!nameEdited) name.Text = ModelRules.NameFrom(label ?? b.Replace('-', ' '));
            settingAuto = false;
        }

        void Submit()
        {
            var s = src.Text.Trim(); var k = key.Text.Trim(); var n = name.Text.Trim();
            string err = null;
            if (isFile ? !ModelRules.FilePath.IsMatch(s) : !ModelRules.HfId.IsMatch(s)) err = isFile ? "That file path can't be used." : "Write it as user/repo:QUANT, e.g. unsloth/gemma-4-12b-it-GGUF:Q4_K_M";
            else if (!ModelRules.Key.IsMatch(k)) err = "Key: lowercase letters, digits, . _ - (max 64), starting with a letter or digit.";
            else if (!ModelRules.Name.IsMatch(n)) err = "Display name: letters, digits, spaces and . _ : ( ) + / - only (max 80).";
            else if (outp.Value > ctx.Value) err = "Max reply can't be larger than the context.";
            var sb = new StringBuilder();
            sb.Append("-Action add ").Append(isFile ? "-File " : "-Id ").Append(ModelScript.Q(s))
              .Append(" -Key ").Append(k).Append(" -Name ").Append(ModelScript.Q(n))
              .Append(" -Context ").Append((int)ctx.Value).Append(" -Output ").Append((int)outp.Value);
            if (moeOn.Checked) sb.Append(" -NCpuMoe ").Append((int)moe.Value);
            foreach (var p in new[] { Tuple.Create("-Temp", temp), Tuple.Create("-TopP", topP), Tuple.Create("-TopK", topK), Tuple.Create("-MinP", minP) })
            {
                var v = p.Item2.Text.Trim();
                if (v.Length == 0) continue;
                if (!ModelRules.Num.IsMatch(v)) { err = err ?? ("Sampling values must be plain numbers (" + p.Item1.Substring(1) + ")."); continue; }
                sb.Append(' ').Append(p.Item1).Append(' ').Append(v);
            }
            if (err != null) { MessageBox.Show(this, err, "AgentLab"); return; }
            Source = s; ScriptArgs = sb.ToString();
            DialogResult = DialogResult.OK; Close();
        }
    }
}
