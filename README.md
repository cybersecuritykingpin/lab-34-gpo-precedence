# Lab 34 — Troubleshoot GPO precedence

A Group Policy Object (GPO) is supposed to configure a server, and it doesn't. Your job is to find out why and fix it, the same way you would on a real help-desk or sysadmin ticket.

You deploy a small Active Directory environment in your own Azure subscription: a domain controller, **DC01**, and a member server, **APP01**. A script breaks Group Policy in one of five ways. Each break comes with a ticket. You investigate with the same tools admins use at work, fix the cause, and run a verifier that reports `PASS` or `FAIL`.

## What you'll learn

Windows applies Group Policy in a fixed order, often called **LSDOU**:

1. **L**ocal policy on the computer itself
2. **S**ite: GPOs linked to the Active Directory site
3. **D**omain: GPOs linked to the domain
4. **O**U: GPOs linked to organizational units, parent OU first, then child OU

When two GPOs configure the same setting, **the one applied last wins**. So an OU's GPO normally beats a domain GPO. Four things change that, and this lab makes you run into each one:

- **Enforced** on a GPO link stops lower-level GPOs from overriding it.
- **Block Inheritance** on an OU stops GPOs from higher levels from reaching it, unless their link is Enforced.
- **Link order**: when several GPOs are linked to the same OU, link order 1 wins.
- **Scope**: a GPO only applies to computers in the container it's linked to, and only if its security filtering lets them apply it.

Microsoft's reference: [Group Policy processing](https://learn.microsoft.com/windows-server/identity/ad-ds/manage/group-policy/group-policy-processing).

## The environment

```text
corp.example.test
├── Corp
│   ├── Servers         ← APP01 belongs here. "Corp Server Baseline" is linked here.
│   ├── Workstations
│   └── Users
├── Computers (default container)
└── Domain Controllers  ← DC01

Domain root: "Corp Domain Baseline" is linked here and applies to every computer.
```

Two GPOs matter:

| GPO | Linked to | Sets |
|---|---|---|
| Corp Domain Baseline | The domain | Logon banner "Corp Notice", and hides the last signed-in user name |
| Corp Server Baseline | Corp › Servers | Logon banner "Corp Server Notice" for servers |

When everything works, APP01 shows the **Corp Server Notice** banner when you log on (the OU GPO wins), and still hides the last signed-in user (from the domain GPO).

## 1. Deploy the lab

You need:

- An Azure subscription where you can create a resource group, two Windows VMs, networking, and VM Run Commands
- [Terraform](https://developer.hashicorp.com/terraform/install) 1.7 or later and the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
- A Remote Desktop client
- Your current public IPv4 address (search "what is my IP")

Run these commands locally from the repository root:

```sh
az login
terraform init
terraform apply
```

Enter your Azure subscription ID and your public IPv4 address with `/32` on the end, for example `203.0.113.42/32`. Review the plan and approve it.

Terraform creates both VMs, promotes DC01 to a new forest, joins APP01 to the domain, and builds the healthy Group Policy setup. Each VM restarts once on its own. **The whole apply takes about 30–45 minutes.** Azure charges apply while the lab exists.

When it finishes, get your connection details:

```sh
terraform output -raw dc_rdp_address
terraform output -raw app01_rdp_address
terraform output -raw domain_admin_password
```

Run the password command in a private terminal. Terraform state holds the generated passwords, so keep state, plans, and passwords private until teardown is complete.

## 2. Connect

Use Remote Desktop to connect to both servers as `CORP\Administrator` with the domain admin password:

- **DC01** is where you run the lab script and make AD and GPO changes.
- **APP01** is the server with the problem. Log on there to see the symptom and collect evidence.

The logon banner appears on APP01 when you connect. It's one of your main clues, so read it every time.

## 3. Work a ticket

On DC01, open **Windows PowerShell as Administrator** and start a scenario:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
```

The script breaks the environment and prints the ticket. Then:

1. Reproduce the symptom on APP01. Sign out and reconnect to see the current banner.
2. Collect evidence (see the tools below).
3. Find the cause and fix it on DC01.
4. Check your fix:

   ```powershell
   C:\Lab\Invoke-Lab.ps1 -Action Verify
   ```

Verify refreshes policy on APP01, checks what it actually applied, and confirms your fix didn't change what workstations receive. A fix that works only by breaking something else fails.

Work through scenarios 1 to 5. Each `Break` starts from a clean, healthy state.

| Scenario | Ticket |
|---|---|
| 1 | APP01 shows the generic banner, not the server banner |
| 2 | An audit says APP01 is missing the domain-wide baseline |
| 3 | APP01 shows an old banner nobody remembers creating |
| 4 | A rebuilt APP01 ignores all server policy |
| 5 | Server policy stopped applying after someone "tightened" it |

Stuck? The answers and explanations are in [SOLUTIONS.md](SOLUTIONS.md). Try each ticket on your own first.

### Tools to use

On **APP01**, in an elevated Command Prompt or PowerShell window:

| Command | What it tells you |
|---|---|
| `gpresult /r /scope computer` | Which GPOs applied, which were filtered out, and why |
| `gpresult /h C:\gp.html` | Full report, including which GPO **won** each setting |
| `gpupdate /force` | Reapply policy now, without waiting for the background refresh |

On **DC01**, open **Group Policy Management** (`gpmc.msc`):

- Select an OU, then **Group Policy Inheritance** shows every GPO that reaches it, in precedence order.
- Select a GPO link to see **Enforced**, **Link Enabled**, and **Security Filtering**.
- **Group Policy Results** runs the same report as `gpresult` for APP01, from DC01.
- **Group Policy Modeling** shows what *would* apply if you moved APP01 or changed its groups.

On DC01 in PowerShell:

```powershell
Get-GPInheritance -Target 'OU=Servers,OU=Corp,DC=corp,DC=example,DC=test'
Get-ADComputer APP01 -Properties MemberOf
```

### Start over

If you get lost or break something else, restore the healthy state:

```powershell
C:\Lab\Invoke-Lab.ps1 -Action Reset
```

## 4. Tear down

From your local repository, record the resource group name, then destroy everything. Enter the same values you used to deploy.

```sh
terraform output -raw resource_group_name
terraform destroy
az group exists --name YOUR_LAB_RESOURCE_GROUP --subscription YOUR_SUBSCRIPTION_ID
```

The last command should print `false`. After teardown, delete local state backups, saved plans, and any copies of the passwords.

## Troubleshooting the lab itself

- **Apply fails at `initialize-forest`, `join-domain`, or `initialize-lab`.** Read that step's output in the Azure portal: open the VM, then **Operations → Run command**. From the command line: `az vm run-command show --resource-group YOUR_LAB_RESOURCE_GROUP --vm-name lab34-dc --name initialize-lab --expand instanceView`. Use `lab34-app01` and `join-domain` for the join step. Run `terraform apply` again to retry; finished steps are skipped.
- **RDP times out.** Make sure both VMs are running and that your public IP still matches the `/32` you entered. If it changed, run `terraform apply` with the new address.
- **You can't log on to APP01 with the domain account.** Log on as `.\labbootstrap` with `terraform output -raw bootstrap_password`, then check that APP01 can reach DC01.
- **Verify says it can't reach APP01.** Wait for APP01 to finish any restart and try again.
- **Terraform reports a VM size restriction.** Pick a size or region your subscription allows: `-var 'vm_size=YOUR_SIZE'`, `-var 'member_vm_size=YOUR_SIZE'`, or `-var 'location=YOUR_REGION'`. Use the same values at teardown.

## Safety notes

- Inbound RDP is allowed only from the single IP address you enter. Everything else from the internet is denied. No scenario changes the network rules or Remote Desktop.
- Each VM reaches the internet outbound through its own public IP (for Windows Update and activation). Nothing from the internet can start a connection to the VMs except RDP from your IP.
- All names, accounts, and the `corp.example.test` domain are fictional.

To check the Terraform configuration locally, run `terraform fmt -check -recursive`, `terraform validate`, and `terraform test` after `terraform init`.

## License

[MIT](LICENSE)
