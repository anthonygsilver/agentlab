# agentlab

agentlab gives an AI agent a Linux machine of its own on a Windows PC, with administrator rights inside it, and
walls it off from the PC and the home network. The agent uses a language model that runs on the same PC. It is a
set of PowerShell, Bash and Python scripts for two VirtualBox machines, and a small Windows app to run them.

- **The agent's machine** (Ubuntu) has one network card, and it leads only to the gateway.
- **The gateway** (Debian) has a firewall that drops whatever no rule allows. Through it the agent reaches the
  internet and exactly one service on the PC: the model's server.
- **A switch, the latch,** sends the agent's traffic either through your home connection or only through a
  [Mullvad](https://mullvad.net) VPN tunnel. If the tunnel drops, the agent has no internet.

```
Internet ── VirtualBox NAT ── gw wan0
                              gw host0 10.77.0.2 ── private link ── PC 10.77.0.1, llama-server :8080
                              gw lan0  10.66.0.1 ── internal net ── agent 10.66.0.10
```

This is a personal project, built for one PC and published so that others can read it and take parts of it. It is
**not an installer**. Read [Known limits](#known-limits) before you rely on it.

## What you need

- **Windows 10 or 11** and an administrator account. It was built and used on Windows 11 Home.
- **[VirtualBox](https://www.virtualbox.org).** Used with 7.2.22.
- **Git for Windows** (its `gpg` checks the signatures of the Linux images) and Windows' own OpenSSH client.
- **An NVIDIA graphics card.** The scripts install the CUDA build of llama.cpp. The settings in
  `models.example.json` were tuned for a card with 12 GB and a PC with 32 GB of memory.
- **About 50 GB of disk space for the two virtual disks when they are full**, 3.5 GB for the Linux images, and the
  model files (20.8 GiB for the one in the example).
- **A Mullvad account**, only for VPN mode.

## Setup

These steps come from the log of the one time it was built. They have not been repeated from the start on a
second PC, so expect to fix something. Read each script before you run it: they change network adapters and
Windows Firewall rules. Use a PowerShell window opened **as administrator**.

**1. Get the files.** Every path is fixed to `C:\agentlab`, so clone it there:

```powershell
git clone https://github.com/anthonygsilver/agentlab C:\agentlab
Set-ExecutionPolicy -Scope Process Bypass      # for this window only
cd C:\agentlab\scripts
.\00-init.ps1                                  # folders; locks secrets\ and keys\ to your account
.\10-host-network.ps1                          # the private link and its firewall rules
.\20-fetch-isos.ps1                            # Debian and Ubuntu images, signatures checked
```

If an image is no longer offered because a newer version is out, change the file name in `20-fetch-isos.ps1`,
`30-create-gw.ps1` and `40-create-agent.ps1`.

**2. Make the SSH keys.** Press Enter for an empty passphrase, because the scripts log in on their own. Then add
the contents of `ssh-config.example` to `%USERPROFILE%\.ssh\config`.

```powershell
foreach ($k in 'ops_gw', 'ops_agent', 'agent_agent') { ssh-keygen -t ed25519 -f "C:\agentlab\keys\${k}_ed25519" }
.\00-init.ps1                                  # again, to lock the new files
```

**3. The gateway.** Create it, open a temporary way in, and install Debian by hand in its window:

```powershell
$vbm = "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe"
.\30-create-gw.ps1
& $vbm modifyvm gw --natpf1 "ssh-temp,tcp,127.0.0.1,2222,,22"
& $vbm startvm gw --type gui
```

In the installer choose the network card `enp0s3`, the hostname `gw`, an empty root password, a user named `ops`,
the whole disk, and only "SSH server" and "standard system utilities". Then, over `ssh -p 2222 ops@127.0.0.1`:

- put `keys\ops_gw_ed25519.pub` into `/home/ops/.ssh/authorized_keys` (folder 700, file 600);
- create `/etc/sudoers.d/90-ops` with the line `ops ALL=(ALL) NOPASSWD:ALL`, mode 0440, and check it with
  `sudo visudo -c`;
- copy `gw-setup-base.sh` over, run it with `sudo bash`, and restart the machine.

The gateway now answers only on the private link. Log in once with
`ssh -o HostKeyAlias=[127.0.0.1]:2222 gw`, which checks that it is the same machine, and add its key to
`known_hosts` for `10.77.0.2`. Then close the temporary way in and switch the firewall on:

```powershell
& $vbm controlvm gw natpf1 delete ssh-temp
.\Set-AgentNet.ps1 -Mode direct
```

**4. The agent's machine.** Install Ubuntu Server by hand: user `ops`, hostname `agent`, with the OpenSSH server
and no snaps.

```powershell
.\40-create-agent.ps1
& $vbm startvm agent --type gui
```

The installer did not keep the network address here. If yours does not either, log in at its console and run
`sudo ip addr add 10.66.0.10/24 dev enp0s3`. Note the ED25519 fingerprint that the console shows, then:

```powershell
.\55-agent-bootstrap.ps1 -ConsoleFingerprint 'SHA256:...'
.\60-agent-setup.ps1
```

**5. The model's server and OpenCode.** The first `sync` writes the server's settings and then ends with an error
about OpenCode, which is not installed yet. The second one completes it.

```powershell
$b = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
[IO.File]::WriteAllText('C:\agentlab\secrets\llama-api-key', -join ($b | ForEach-Object { $_.ToString('x2') }))
.\00-init.ps1
Copy-Item ..\models.example.json ..\models.json
.\70-install-llama.ps1
.\llama-models.ps1 -Action sync
.\start-llama.ps1                              # downloads the model the first time
.\60-agent-setup.ps1 -NoReboot                 # brings the new key to the agent's machine
.\65-agent-opencode.ps1
.\66-agent-ui-helpers.ps1
.\llama-models.ps1 -Action sync
```

`start-llama.ps1` ties the server to processors 0, 2, 4, 6, 8 and 10 (`/affinity 555`), and `llama-models.ps1`
sets six threads. That suits an i5-12600K. Change both for another processor.

**6. The app, the checks and the snapshot.**

```powershell
..\app\build-app.ps1                           # AgentLab.exe, with the compiler that is part of Windows
.\check-all.ps1
.\take-clean-base.ps1                          # the snapshot that "Reset agent" returns to
```

**7. VPN mode, if you want it.** Create a WireGuard configuration at Mullvad with one server and IPv4 only, save it
as `C:\agentlab\secrets\mullvad.conf`, and run `.\50-gw-mullvad.ps1`. If the Mullvad app also runs on the PC, allow
"Local network sharing" in it, or it cuts the private link.

## Using it

`AgentLab.exe` asks for administrator rights, because VirtualBox shows the machines only to the account level that
started them. It has four tabs:

- **System**: the state of both machines, the model and the latch; start, stop, switch, check, reset.
- **Agent chats**: every OpenCode chat with its reasoning, tool calls and output. A new chat opens OpenCode in a
  terminal window without administrator rights, in the folder you choose.
- **Agent setup**: standing instructions, system prompts, tools and skills. Each change is backed up and
  test-loaded, and a preview shows exactly what the model receives.
- **Models**: the models that the server offers. Add one from Hugging Face or from a file on the PC.

The same from PowerShell:

```powershell
.\agentlab-vms.ps1 -Action start               # or stop; no argument shows the state
.\Set-AgentNet.ps1 -Mode mullvad               # or direct; no argument shows the mode
.\reset-agent.ps1                              # back to the snapshot; everything since then is lost
.\llama-models.ps1                             # list the models
ssh agent-sandbox                              # log in as the agent's user, then run: opencode
```

`scripts\frost-agent.ps1` is an example of an agent tuned for a small model, with its own prompt, skill and a test of
four tasks. It needs a model with the key you give it in `-Model`.

## What the checks cover

`check-all.ps1` runs 44 checks in direct mode: 14 on the PC, 19 on the gateway and 11 from inside the agent's
machine. Ten of them try a path that must be closed, such as your router or the PC itself. The others read settings
or confirm that something works. All 44 passed together in November 2026. VPN mode was checked on the gateway and with
`kill-switch-test.ps1`, which stops the tunnel and confirms that the agent has no internet. The model's server was off
during that run, so there is no run in VPN mode in which everything passed.

The copy in this repository differs a little from the one that was tested. The router's address is now found
instead of fixed, the host key's fingerprint has to be given, and comments were cleaned up.

## Known limits

- **The agent can send out whatever it can read.** In both modes it reaches any public website. Do not put
  anything into its machine that must stay private.
- **In direct mode, websites see your home address.** What the agent does online comes from your connection.
- **The agent is administrator in its machine.** It can change OpenCode's permission rules there. The walls are the
  gateway, VirtualBox and Windows Firewall, not those rules.
- **The walls are as strong as VirtualBox and llama-server.** The agent can talk to the model's server, so a flaw in
  it would be a way to the PC. The server runs without administrator rights and needs a key.
- **VirtualBox's NAT can lead from the gateway to services meant only for the PC itself** (`127.0.0.1`). The documented
  switch for this did not persist in 7.2.22, so `30-create-gw.ps1` sets an override, and `verify-host.ps1` checks
  the value in the log of the last start.
- **The clocks of the machines can be a day behind** after they were paused. Updates then fail as "not yet valid", and
  a fresh VPN tunnel looks old to the check.
- **Versions are pinned** to what was used: llama.cpp b12628, OpenCode 2.3.2, Debian 13.8 and Ubuntu 26.04.1.
  `agent-history.py` also reads one table of OpenCode's database, which another version may change.
- **Only IPv4.** IPv6 is switched off in both machines.

## Remove everything

As administrator. This deletes both machines, the keys and the models' settings for good:

```powershell
$vbm = "$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe"
& $vbm controlvm agent poweroff; & $vbm controlvm gw poweroff
& $vbm unregistervm agent --delete
& $vbm unregistervm gw --delete
& $vbm hostonlyif remove "VirtualBox Host-Only Ethernet Adapter"   # only if nothing else uses it
Get-NetFirewallRule -Name 'agentlab-*' | Remove-NetFirewallRule
Remove-Item -Recurse -Force C:\agentlab
```

Then delete the `agentlab` block from `%USERPROFILE%\.ssh\config`, and the lines for `10.77.0.2`, `10.66.0.10` and
`[127.0.0.1]:2222` from `known_hosts`. Downloaded models are in `%USERPROFILE%\.cache\huggingface\hub`.

## License

[MIT](LICENSE). The scripts download VirtualBox guests, llama.cpp, OpenCode and models from their own sources; each
has its own license, and none of them is part of this repository. agentlab has no connection to Mullvad, Oracle,
OpenCode or the makers of the models.
