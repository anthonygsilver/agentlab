// AgentSetup.cs - "Agent setup" tab: OpenCode's standing instructions, system prompts, tools and skills.
// Talks to /usr/local/sbin/agentlab-agentconfig on the agent VM (ssh agent = ops, sudo -n). See that script for
// which OpenCode config fields it writes. Nothing here touches the API key.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace AgentLab
{
    static class Remote
    {
        public const string Tool = "sudo -n /usr/local/sbin/agentlab-agentconfig";

        // ssh agent '<cmd>' with a UTF-8 payload on stdin (.NET Framework can't set the stdin encoding, so write bytes)
        public static CmdResult SshWithInput(string host, string remoteCommand, string input, int timeoutMs)
        {
            var psi = new ProcessStartInfo(Paths.Ssh, "-o BatchMode=yes -o ConnectTimeout=5 " + host + " " + remoteCommand);
            psi.UseShellExecute = false; psi.CreateNoWindow = true;
            psi.RedirectStandardInput = true; psi.RedirectStandardOutput = true; psi.RedirectStandardError = true;
            psi.StandardOutputEncoding = Encoding.UTF8; psi.StandardErrorEncoding = Encoding.UTF8;
            try
            {
                using (var p = Process.Start(psi))
                {
                    var so = p.StandardOutput.ReadToEndAsync();
                    var se = p.StandardError.ReadToEndAsync();
                    var bytes = new UTF8Encoding(false).GetBytes(input ?? "");
                    p.StandardInput.BaseStream.Write(bytes, 0, bytes.Length);
                    p.StandardInput.BaseStream.Flush();
                    p.StandardInput.Close();
                    if (!p.WaitForExit(timeoutMs)) { try { p.Kill(); } catch { } return new CmdResult { Code = -1, Err = "timed out" }; }
                    p.WaitForExit();
                    return new CmdResult { Code = p.ExitCode, Out = so.Result, Err = se.Result };
                }
            }
            catch (Exception e) { return new CmdResult { Code = -1, Err = e.Message }; }
        }
    }

    class AgentSetupPanel : UserControl
    {
        static readonly string[] EffectLabels = { "Allow (default)", "Ask first", "Deny" };
        static readonly string[] EffectValues = { "", "ask", "deny" };
        static readonly Dictionary<string, string> AgentInfo = new Dictionary<string, string>
        {
            { "build",   "Build - the default agent you chat with." },
            { "plan",    "Plan - explores and plans without editing project files (OpenCode adds its own plan-mode rules on top)." },
            { "general", "General - subagent for research and multi-step work." },
            { "explore", "Explore - read-only search subagent." },
            { "title",   "Title - internal helper that names each chat." },
            { "summary", "Summary - internal helper that summarizes sessions." },
        };

        readonly Action<string> log;
        readonly ListBox sections = new ListBox();
        readonly Panel content = new Panel();
        readonly Label status = new Label();
        readonly Button loadBtn = new Button(), saveBtn = new Button(), previewBtn = new Button();
        readonly Dictionary<string, Control> pages = new Dictionary<string, Control>();

        // model
        IDictionary<string, object> reference;
        string instructions = "";
        readonly Dictionary<string, string> prompts = new Dictionary<string, string>();       // agent -> override ("" = built-in)
        readonly Dictionary<string, bool> useCustom = new Dictionary<string, bool>();
        readonly Dictionary<string, string> toolRules = new Dictionary<string, string>();
        readonly Dictionary<string, string> skillRules = new Dictionary<string, string>();
        readonly Dictionary<string, Dictionary<string, string>> customSkills = new Dictionary<string, Dictionary<string, string>>();
        List<string> promptAgents = new List<string>();
        bool dirty, busy, loaded;

        public bool Loaded { get { return loaded; } }

        public AgentSetupPanel(Action<string> log)
        {
            this.log = log;
            Dock = DockStyle.Fill;
            Padding = new Padding(6);

            var intro = new Label
            {
                Dock = DockStyle.Top, AutoSize = false, Height = 40, ForeColor = Color.DimGray,
                Text = "What OpenCode tells the model in the agent VM. Changes apply to new messages, including in chats " +
                       "that are already open. Every save is checked (OpenCode must still load it) and backed up in the VM."
            };

            sections.Dock = DockStyle.Fill; sections.IntegralHeight = false; sections.Font = new Font("Segoe UI", 10f);
            sections.SelectedIndexChanged += delegate { ShowSection(); };
            var split = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Vertical, FixedPanel = FixedPanel.Panel1 };
            split.Panel1.Controls.Add(sections);
            content.Dock = DockStyle.Fill; content.Padding = new Padding(10, 0, 0, 0);
            split.Panel2.Controls.Add(content);
            HandleCreated += delegate { try { split.SplitterDistance = 230; } catch { } };

            var bottom = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Padding = new Padding(0, 6, 0, 0) };
            loadBtn.Text = "Reload from VM"; saveBtn.Text = "Save to agent VM"; previewBtn.Text = "Preview what the model receives";
            foreach (var b in new[] { saveBtn, loadBtn, previewBtn }) { b.AutoSize = true; b.MinimumSize = new Size(130, 32); bottom.Controls.Add(b); }
            saveBtn.Font = new Font(Font, FontStyle.Bold);
            loadBtn.Click += delegate { if (!dirty || Confirm("Discard your unsaved changes and reload from the VM?")) Reload(); };
            saveBtn.Click += delegate { Save(); };
            previewBtn.Click += delegate { Preview(); };
            status.AutoSize = true; status.Margin = new Padding(12, 9, 3, 3); status.ForeColor = Color.DimGray;
            bottom.Controls.Add(status);

            Controls.Add(split);
            Controls.Add(bottom);
            Controls.Add(intro);
            SetBusy(false);
            status.Text = "Not loaded yet.";
        }

        bool Confirm(string msg) { return MessageBox.Show(this, msg, "AgentLab", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) == DialogResult.OK; }

        void SetBusy(bool on)
        {
            busy = on;
            loadBtn.Enabled = !on; saveBtn.Enabled = !on && loaded; previewBtn.Enabled = !on && loaded;
            UseWaitCursor = on;
        }

        void MarkDirty() { if (!dirty) { dirty = true; status.Text = "Unsaved changes."; status.ForeColor = Color.DarkOrange; } }

        // ------------------------------------------------------------------ load
        public async void Reload()
        {
            if (busy) return;
            SetBusy(true);
            status.ForeColor = Color.DimGray; status.Text = "Loading from the agent VM...";
            var r = await Task.Run(() => Cmd.Ssh("agent", Remote.Tool + " get", 600000));
            SetBusy(false);
            if (r.Code != 0) { status.ForeColor = Color.Firebrick; status.Text = "Could not load: " + First(r.Err + r.Out); return; }
            object j;
            try { j = Json.Parse(r.Out); } catch (Exception e) { status.Text = "Bad reply from the VM: " + e.Message; return; }
            reference = Json.Get(j, "reference") as IDictionary<string, object>;
            var st = Json.Get(j, "state");
            instructions = Json.Str(Json.Get(st, "instructions"));
            promptAgents = Json.List(Json.Get(j, "promptAgents")).Select(x => Json.Str(x)).ToList();
            prompts.Clear(); useCustom.Clear(); toolRules.Clear(); skillRules.Clear(); customSkills.Clear();
            foreach (var a in promptAgents)
            {
                var v = Json.Str(Json.Get(st, "prompts", a));
                prompts[a] = v; useCustom[a] = v.Trim().Length > 0;
            }
            var tr = Json.Get(st, "tools") as IDictionary<string, object>;
            if (tr != null) foreach (var kv in tr) toolRules[kv.Key] = Json.Str(kv.Value);
            var sr = Json.Get(st, "skills") as IDictionary<string, object>;
            if (sr != null) foreach (var kv in sr) skillRules[kv.Key] = Json.Str(kv.Value);
            var cs = Json.Get(st, "customSkills") as IDictionary<string, object>;
            if (cs != null)
                foreach (var kv in cs)
                    customSkills[kv.Key] = new Dictionary<string, string> {
                        { "name", Json.Str(Json.Get(kv.Value, "name")) }, { "description", Json.Str(Json.Get(kv.Value, "description")) },
                        { "body", Json.Str(Json.Get(kv.Value, "body")) } };
            loaded = true; dirty = false;
            BuildPages();
            status.ForeColor = Color.DimGray;
            status.Text = "Loaded " + DateTime.Now.ToString("HH:mm:ss") + "  (built-in reference captured from OpenCode " +
                          Json.Str(Json.Get(reference, "opencodeVersion")).Replace("opencode ", "") + ")";
            SetBusy(false);
        }

        static string First(string s) { s = (s ?? "").Trim(); int i = s.IndexOf('\n'); return i < 0 ? s : s.Substring(0, i); }
        static string Crlf(string s) { return (s ?? "").Replace("\r\n", "\n").Replace("\n", "\r\n"); }
        static string Lf(string s) { return (s ?? "").Replace("\r\n", "\n"); }

        // ------------------------------------------------------------------ pages
        void BuildPages()
        {
            var keep = sections.SelectedItem as string;
            sections.Items.Clear();
            foreach (var c in pages.Values) c.Dispose();
            pages.Clear();

            pages["Standing instructions"] = InstructionsPage();
            foreach (var a in promptAgents) pages["Prompt: " + a] = PromptPage(a);
            pages["Tools"] = ToolsPage();
            pages["Skills"] = SkillsPage();
            foreach (var k in pages.Keys) sections.Items.Add(k);
            sections.SelectedItem = keep != null && pages.ContainsKey(keep) ? keep : "Standing instructions";
            ShowSection();
        }

        void ShowSection()
        {
            content.Controls.Clear();
            var k = sections.SelectedItem as string;
            if (k != null && pages.ContainsKey(k)) content.Controls.Add(pages[k]);
        }

        static Label Note(string text, Color? color = null)
        {
            return new Label { Text = text, Dock = DockStyle.Top, AutoSize = false, Height = 38, ForeColor = color ?? Color.DimGray, Padding = new Padding(0, 0, 0, 4) };
        }

        static Label Title(string text)
        {
            return new Label { Text = text, Dock = DockStyle.Top, AutoSize = false, Height = 30, Font = new Font("Segoe UI", 12f, FontStyle.Bold) };
        }

        static TextBox Editor()
        {
            return new TextBox { Multiline = true, ScrollBars = ScrollBars.Both, WordWrap = true, AcceptsReturn = true, AcceptsTab = true,
                                 Dock = DockStyle.Fill, Font = new Font("Consolas", 10f) };
        }

        Control InstructionsPage()
        {
            var p = new Panel { Dock = DockStyle.Fill };
            var box = Editor();
            box.Text = Crlf(instructions);
            box.TextChanged += delegate { instructions = Lf(box.Text); MarkDirty(); };
            p.Controls.Add(box);
            p.Controls.Add(Note("Added for every agent, after its system prompt (stored as /etc/opencode/agentlab-instructions.md). " +
                                "Leave empty for none. Example: the math-formatting rule that keeps LaTeX out of the terminal."));
            p.Controls.Add(Title("Standing instructions (all agents)"));
            return p;
        }

        string BuiltIn(string agent) { return Json.Str(Json.Get(reference, "agentPrompts", agent)); }

        Control PromptPage(string agent)
        {
            var p = new Panel { Dock = DockStyle.Fill };
            var box = Editor();
            var use = new CheckBox { Text = "Use my own prompt for this agent (replaces the built-in one)", Dock = DockStyle.Top, Height = 28, Checked = useCustom[agent] };
            var reset = new Button { Text = "Copy built-in text into the editor", AutoSize = true, Dock = DockStyle.Bottom, Height = 32 };
            var builtin = BuiltIn(agent);
            Action refresh = () =>
            {
                box.ReadOnly = !use.Checked;
                box.BackColor = use.Checked ? Color.White : Color.FromArgb(242, 242, 242);
                reset.Enabled = use.Checked;
                box.Text = Crlf(use.Checked ? prompts[agent] : builtin);
            };
            use.CheckedChanged += delegate
            {
                useCustom[agent] = use.Checked;
                if (use.Checked && prompts[agent].Trim().Length == 0) prompts[agent] = builtin;
                refresh(); MarkDirty();
            };
            box.TextChanged += delegate { if (use.Checked) { prompts[agent] = Lf(box.Text); MarkDirty(); } };
            reset.Click += delegate { if (Confirm("Replace the editor text with the built-in prompt?")) { prompts[agent] = builtin; box.Text = Crlf(builtin); MarkDirty(); } };
            refresh();
            p.Controls.Add(box);
            p.Controls.Add(reset);
            p.Controls.Add(use);
            p.Controls.Add(Note(AgentInfo.ContainsKey(agent) ? AgentInfo[agent] + "  OpenCode still adds the standing instructions, " +
                                "tool catalog, skill list, date and working directory after this prompt." : ""));
            p.Controls.Add(Title("System prompt: " + agent + (use.Checked ? "" : "   (built-in)")));
            if (string.IsNullOrEmpty(builtin))
                p.Controls.Add(Note("No built-in prompt was captured for this agent.", Color.Firebrick));
            return p;
        }

        DataGridView Grid()
        {
            var g = new DataGridView
            {
                Dock = DockStyle.Fill, AllowUserToAddRows = false, AllowUserToDeleteRows = false, RowHeadersVisible = false,
                SelectionMode = DataGridViewSelectionMode.FullRowSelect, MultiSelect = false, BackgroundColor = Color.White,
                AutoSizeRowsMode = DataGridViewAutoSizeRowsMode.AllCells, EditMode = DataGridViewEditMode.EditOnEnter
            };
            g.DefaultCellStyle.WrapMode = DataGridViewTriState.True;
            // commit combo changes immediately
            g.CurrentCellDirtyStateChanged += delegate { if (g.IsCurrentCellDirty) g.CommitEdit(DataGridViewDataErrorContexts.Commit); };
            g.DataError += (s, e) => { e.ThrowException = false; };
            return g;
        }

        static DataGridViewComboBoxColumn EffectColumn()
        {
            var c = new DataGridViewComboBoxColumn { HeaderText = "Setting", Width = 130, FlatStyle = FlatStyle.Flat };
            c.Items.AddRange(EffectLabels);
            return c;
        }

        static string EffLabel(string value) { int i = Array.IndexOf(EffectValues, value ?? ""); return EffectLabels[i < 0 ? 0 : i]; }
        static string EffValue(object label) { int i = Array.IndexOf(EffectLabels, Convert.ToString(label)); return EffectValues[i < 0 ? 0 : i]; }

        static string Short(string d)
        {
            d = Regex.Replace(d ?? "", @"\s+", " ").Trim();
            int dot = d.IndexOf(". ");
            if (dot > 0 && dot < 220) d = d.Substring(0, dot + 1);
            return d.Length > 240 ? d.Substring(0, 240) + "..." : d;
        }

        Control ToolsPage()
        {
            var p = new Panel { Dock = DockStyle.Fill };
            var g = Grid();
            g.Columns.Add(new DataGridViewTextBoxColumn { HeaderText = "Tool", Width = 190, ReadOnly = true });
            g.Columns.Add(EffectColumn());
            g.Columns.Add(new DataGridViewTextBoxColumn { HeaderText = "What it does (OpenCode's own description, not editable)", ReadOnly = true, AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill });
            var names = new List<string>();
            foreach (var t in Json.List(Json.Get(reference, "tools")))
            {
                var n = Json.Str(Json.Get(t, "name"));
                names.Add(n);
                g.Rows.Add(n, EffLabel(toolRules.ContainsKey(n) ? toolRules[n] : ""), Short(Json.Str(Json.Get(t, "description"))));
            }
            g.Rows.Add("browser", EffLabel(toolRules.ContainsKey("browser") ? toolRules["browser"] : ""), "Controls the browser of the OpenCode desktop app (not available here; OpenCode already denies it).");
            g.CellValueChanged += (s, e) =>
            {
                if (e.RowIndex < 0 || e.ColumnIndex != 1) return;
                var n = Convert.ToString(g.Rows[e.RowIndex].Cells[0].Value);
                var v = EffValue(g.Rows[e.RowIndex].Cells[1].Value);
                if (v == "") toolRules.Remove(n); else toolRules[n] = v;
                MarkDirty();
            };
            p.Controls.Add(g);
            p.Controls.Add(Note("Applies to build, plan, general and explore; it never loosens their built-in limits. \"Ask first\" " +
                                "shows an approval prompt in the OpenCode window. \"edit\" also covers write. Denying \"execute\" " +
                                "removes Code Mode (its 8 opencode.* tools are then listed directly)."));
            p.Controls.Add(Title("Tools"));
            return p;
        }

        Control SkillsPage()
        {
            var p = new Panel { Dock = DockStyle.Fill };
            var g = Grid();
            g.Columns.Add(new DataGridViewTextBoxColumn { HeaderText = "Skill", Width = 150, ReadOnly = true });
            g.Columns.Add(new DataGridViewTextBoxColumn { HeaderText = "Type", Width = 80, ReadOnly = true });
            g.Columns.Add(EffectColumn());
            g.Columns.Add(new DataGridViewTextBoxColumn { HeaderText = "Description (what the model sees)", ReadOnly = true, AutoSizeMode = DataGridViewAutoSizeColumnMode.Fill });
            Action fill = null;
            fill = () =>
            {
                g.Rows.Clear();
                foreach (var s in Json.List(Json.Get(reference, "builtinSkills")))
                {
                    var id = Json.Str(Json.Get(s, "id"));
                    if (customSkills.ContainsKey(id)) continue;
                    g.Rows.Add(id, "built-in", EffLabel(skillRules.ContainsKey(id) ? skillRules[id] : ""), Short(Json.Str(Json.Get(s, "description"))));
                }
                foreach (var kv in customSkills.OrderBy(x => x.Key))
                    g.Rows.Add(kv.Key, "custom", EffLabel(skillRules.ContainsKey(kv.Key) ? skillRules[kv.Key] : ""), Short(kv.Value["description"]));
            };
            fill();
            g.CellValueChanged += (s, e) =>
            {
                if (e.RowIndex < 0 || e.ColumnIndex != 2) return;
                var id = Convert.ToString(g.Rows[e.RowIndex].Cells[0].Value);
                var v = EffValue(g.Rows[e.RowIndex].Cells[2].Value);
                if (v == "") skillRules.Remove(id); else skillRules[id] = v;
                MarkDirty();
            };
            Func<string> selected = () => g.SelectedRows.Count == 0 ? null : Convert.ToString(g.SelectedRows[0].Cells[0].Value);
            var bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink };
            var add = new Button { Text = "New skill...", AutoSize = true, MinimumSize = new Size(110, 30) };
            var edit = new Button { Text = "Edit skill...", AutoSize = true, MinimumSize = new Size(110, 30) };
            var del = new Button { Text = "Delete skill", AutoSize = true, MinimumSize = new Size(110, 30) };
            add.Click += delegate { if (EditSkill(null)) { fill(); MarkDirty(); } };
            edit.Click += delegate
            {
                var id = selected();
                if (id == null) return;
                if (!customSkills.ContainsKey(id)) { MessageBox.Show(this, "Built-in skills can't be edited, only allowed, set to ask, or denied.", "AgentLab"); return; }
                if (EditSkill(id)) { fill(); MarkDirty(); }
            };
            g.CellDoubleClick += (s, e) => { if (e.RowIndex >= 0 && e.ColumnIndex != 2) edit.PerformClick(); };
            del.Click += delegate
            {
                var id = selected();
                if (id == null || !customSkills.ContainsKey(id)) { MessageBox.Show(this, "Select one of your custom skills to delete.", "AgentLab"); return; }
                if (!Confirm("Delete the custom skill '" + id + "'? (It is removed from the VM when you save; the previous version stays in the VM's backups.)")) return;
                customSkills.Remove(id); skillRules.Remove(id); fill(); MarkDirty();
            };
            bar.Controls.Add(add); bar.Controls.Add(edit); bar.Controls.Add(del);
            p.Controls.Add(g);
            p.Controls.Add(bar);
            p.Controls.Add(Note("The model sees each skill's ID and description and loads the full text when a task matches. " +
                                "\"Deny\" hides a skill completely. Custom skills are stored in /etc/opencode/skills/<id>/SKILL.md."));
            p.Controls.Add(Title("Skills"));
            return p;
        }

        bool EditSkill(string id)
        {
            var isNew = id == null;
            var sk = isNew ? new Dictionary<string, string> { { "name", "" }, { "description", "" }, { "body", "" } } : customSkills[id];
            using (var f = new Form())
            {
                f.Text = isNew ? "New skill" : "Edit skill: " + id;
                f.Size = new Size(820, 640); f.StartPosition = FormStartPosition.CenterParent; f.Font = Font; f.MinimizeBox = false;
                var t = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, Padding = new Padding(10) };
                t.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 110));
                t.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
                var idBox = new TextBox { Text = id ?? "", Dock = DockStyle.Fill, Enabled = isNew };
                var nameBox = new TextBox { Text = sk["name"], Dock = DockStyle.Fill };
                var descBox = new TextBox { Text = sk["description"], Dock = DockStyle.Fill, Multiline = true, Height = 60, ScrollBars = ScrollBars.Vertical };
                var bodyBox = Editor(); bodyBox.Text = Crlf(sk["body"]);
                t.RowStyles.Add(new RowStyle(SizeType.AutoSize)); t.RowStyles.Add(new RowStyle(SizeType.AutoSize));
                t.RowStyles.Add(new RowStyle(SizeType.AutoSize)); t.RowStyles.Add(new RowStyle(SizeType.Percent, 100)); t.RowStyles.Add(new RowStyle(SizeType.AutoSize));
                t.Controls.Add(new Label { Text = "ID", AutoSize = true, Margin = new Padding(3, 6, 3, 3) }, 0, 0); t.Controls.Add(idBox, 1, 0);
                t.Controls.Add(new Label { Text = "Name", AutoSize = true, Margin = new Padding(3, 6, 3, 3) }, 0, 1); t.Controls.Add(nameBox, 1, 1);
                t.Controls.Add(new Label { Text = "Description\n(when to use it)", AutoSize = true, Margin = new Padding(3, 6, 3, 3) }, 0, 2); t.Controls.Add(descBox, 1, 2);
                t.Controls.Add(new Label { Text = "Instructions", AutoSize = true, Margin = new Padding(3, 6, 3, 3) }, 0, 3); t.Controls.Add(bodyBox, 1, 3);
                var buttons = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
                var ok = new Button { Text = "OK", MinimumSize = new Size(90, 30), AutoSize = true };
                var cancel = new Button { Text = "Cancel", MinimumSize = new Size(90, 30), AutoSize = true, DialogResult = DialogResult.Cancel };
                buttons.Controls.Add(cancel); buttons.Controls.Add(ok);
                t.Controls.Add(new Label { Text = "ID: lowercase letters, digits and single hyphens, e.g. data-cleanup.", AutoSize = true, ForeColor = Color.DimGray, Margin = new Padding(3, 9, 3, 3) }, 1, 4);
                t.Controls.Add(buttons, 1, 5);
                f.Controls.Add(t);
                f.CancelButton = cancel;
                ok.Click += delegate
                {
                    var newId = idBox.Text.Trim();
                    if (!Regex.IsMatch(newId, "^[a-z0-9]+(-[a-z0-9]+)*$") || newId.Length > 64)
                    { MessageBox.Show(f, "Use an ID of lowercase letters, digits and single hyphens (max 64), e.g. data-cleanup.", "AgentLab"); return; }
                    if (isNew && customSkills.ContainsKey(newId)) { MessageBox.Show(f, "A custom skill with that ID already exists.", "AgentLab"); return; }
                    if (descBox.Text.Trim().Length == 0) { MessageBox.Show(f, "Add a description: OpenCode only shows skills that have one.", "AgentLab"); return; }
                    customSkills[newId] = new Dictionary<string, string> {
                        { "name", nameBox.Text.Trim() }, { "description", Regex.Replace(descBox.Text, @"\s+", " ").Trim() }, { "body", Lf(bodyBox.Text) } };
                    f.DialogResult = DialogResult.OK;
                };
                return f.ShowDialog(this) == DialogResult.OK;
            }
        }

        // ------------------------------------------------------------------ save / preview
        async void Save()
        {
            if (busy || !loaded) return;
            foreach (var a in promptAgents)
                if (useCustom[a] && prompts[a].Trim().Length == 0)
                { MessageBox.Show(this, "The custom prompt for '" + a + "' is empty. Untick \"Use my own prompt\" to go back to the built-in one.", "AgentLab"); return; }
            var payload = new Dictionary<string, object>
            {
                { "instructions", instructions },
                { "prompts", promptAgents.Where(a => useCustom[a]).ToDictionary(a => a, a => (object)prompts[a]) },
                { "tools", toolRules.ToDictionary(k => k.Key, k => (object)k.Value) },
                { "skills", skillRules.ToDictionary(k => k.Key, k => (object)k.Value) },
                { "customSkills", customSkills.ToDictionary(k => k.Key, k => (object)k.Value.ToDictionary(x => x.Key, x => (object)x.Value)) },
            };
            var json = Json.Compact(payload);
            SetBusy(true);
            status.ForeColor = Color.DimGray; status.Text = "Saving and checking that OpenCode accepts it...";
            var r = await Task.Run(() => Remote.SshWithInput("agent", Remote.Tool + " set", json, 300000));
            SetBusy(false);
            if (r.Code != 0)
            {
                status.ForeColor = Color.Firebrick; status.Text = "Not saved: " + First(r.Err + r.Out);
                MessageBox.Show(this, "Not saved:\n\n" + (r.Err + r.Out).Trim(), "AgentLab", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            log(DateTime.Now.ToString("HH:mm:ss") + "  agent setup " + r.Out.Trim());
            dirty = false;
            Reload();
        }

        async void Preview()
        {
            if (busy || !loaded) return;
            if (dirty && !Confirm("The preview shows the SAVED settings, not your unsaved changes. Continue?")) return;
            SetBusy(true);
            status.ForeColor = Color.DimGray; status.Text = "Building a preview (OpenCode runs once against a local listener; nothing reaches the model)...";
            var r = await Task.Run(() => Cmd.Ssh("agent", Remote.Tool + " capture", 600000));
            SetBusy(false);
            status.Text = dirty ? "Unsaved changes." : "Preview done " + DateTime.Now.ToString("HH:mm:ss");
            if (r.Code != 0) { MessageBox.Show(this, "Preview failed:\n\n" + (r.Err + r.Out).Trim(), "AgentLab"); return; }
            object j;
            try { j = Json.Parse(r.Out); } catch (Exception e) { MessageBox.Show(this, "Bad preview data: " + e.Message, "AgentLab"); return; }
            var sb = new StringBuilder();
            sb.AppendLine("TOOLS the build agent receives: " + string.Join(", ", Json.List(Json.Get(j, "tools")).Select(t => Json.Str(Json.Get(t, "name")))));
            sb.AppendLine("SKILLS advertised: " + string.Join(", ", Json.List(Json.Get(j, "skills")).Select(s => Json.Str(Json.Get(s, "id")))));
            sb.AppendLine();
            sb.AppendLine("SYSTEM MESSAGE (exactly as sent; the working directory is the preview's temporary folder):");
            sb.AppendLine(new string('-', 100));
            sb.Append(Json.Str(Json.Get(j, "system")));
            using (var f = new Form { Text = "What the model receives (build agent)", Size = new Size(1000, 760), StartPosition = FormStartPosition.CenterParent, Font = Font })
            {
                var box = new TextBox { Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = true, Dock = DockStyle.Fill,
                                        Font = new Font("Consolas", 10f), BackColor = Color.White, Text = Crlf(sb.ToString()) };
                f.Controls.Add(box);
                box.Select(0, 0);
                f.ShowDialog(this);
            }
        }
    }
}
