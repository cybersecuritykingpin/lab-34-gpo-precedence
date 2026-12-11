# Lab 34 solutions

**Spoilers.** Try each ticket first. The point is the investigation, not the answer.

Each section gives the cause, the evidence that proves it, the fix, and the rule to remember.

---

## Scenario 1 — Enforced domain GPO

**Cause:** The link for **Corp Domain Baseline** on the domain is set to **Enforced**. Both GPOs set the logon banner. Normally the Servers OU GPO is applied later and wins, but an Enforced link can't be overridden by GPOs lower in the hierarchy.

**Evidence:**

- `gpresult /h` on APP01: the winning GPO for `legalnoticecaption` is Corp Domain Baseline.
- In GPMC, the domain's link to Corp Domain Baseline shows **Enforced: Yes**, and Group Policy Inheritance on Servers lists it at the top.

**Fix:** In GPMC, right-click the Corp Domain Baseline link on the domain and clear **Enforced**. Run `gpupdate /force` on APP01, or just run Verify.

**Trap:** Enforcing Corp Server Baseline as well doesn't work. When two links are Enforced, the one **higher** in the hierarchy wins, so the domain link still beats the OU.

**Rule:** Use Enforced only for settings that must never be overridden, and remember that it beats everything below it.

---

## Scenario 2 — Block Inheritance on Servers

**Cause:** The Servers OU has **Block Inheritance** turned on, so no GPO linked above it, including Corp Domain Baseline, reaches APP01.

**Evidence:**

- `gpresult /r /scope computer` on APP01: Corp Domain Baseline is missing from the applied list.
- In GPMC, the Servers OU shows a blue exclamation icon, and Group Policy Inheritance for Servers no longer lists the domain GPO.
- `Get-GPInheritance -Target 'OU=Servers,OU=Corp,DC=corp,DC=example,DC=test'` shows `GpoInheritanceBlocked : Yes`.

**Fix:** Right-click the Servers OU and clear **Block Inheritance**.

**Trap:** Enforcing Corp Domain Baseline also pushes it through the block. But Enforced then also overrides the server banner, so APP01 shows the wrong banner and Verify fails. Remove the block; don't work around it.

**Rule:** Block Inheritance stops everything above it except Enforced links. Microsoft recommends using it sparingly because it makes troubleshooting harder.

---

## Scenario 3 — Link order

**Cause:** An old GPO, **Server Banner (2019)**, is linked to Servers at **link order 1**. Corp Server Baseline is now order 2. Both set the banner, and link order 1 wins.

**Evidence:**

- `gpresult /h` on APP01: the winning GPO for the banner is Server Banner (2019).
- In GPMC, the Servers OU's **Linked Group Policy Objects** tab lists Server Banner (2019) as order 1.

**Fix:** Remove the old GPO's link from Servers, or disable that link. Moving Corp Server Baseline to order 1 also works. In a real environment, find out who still needs the old GPO before you delete it.

**Rule:** For GPOs linked to the same container, the lowest link order number has the highest precedence.

---

## Scenario 4 — Computer in the wrong container

**Cause:** APP01's computer account is in the default **Computers** container, not the Servers OU. It was rejoined to the domain, and new computer accounts land in Computers by default. You can't link GPOs to the Computers container, so APP01 only gets domain-level GPOs.

**Evidence:**

- `gpresult /r /scope computer` on APP01: the **Computer Name** line shows `CN=APP01,CN=Computers,...`.
- In Active Directory Users and Computers, APP01 is under Computers.

**Fix:** Move APP01 into Corp › Servers, either by dragging it in Active Directory Users and Computers or with:

```powershell
Get-ADComputer APP01 | Move-ADObject -TargetPath 'OU=Servers,OU=Corp,DC=corp,DC=example,DC=test'
```

The next policy refresh picks up the new location. No restart is needed.

**Rule:** GPOs follow where the account sits in AD. Many organizations redirect new computers to a staging OU with `redircmp` so this doesn't happen silently.

---

## Scenario 5 — Security filtering

**Cause:** Someone changed the security filtering on Corp Server Baseline. **Authenticated Users** can now only read it, and only members of the **Lab Servers** group may apply it. APP01 isn't in that group.

**Evidence:**

- `gpresult /r /scope computer` on APP01 lists Corp Server Baseline under **The following GPOs were not applied because they were filtered out**, with the reason **Denied (Security)**.
- In GPMC, the GPO's **Scope** tab shows Lab Servers under Security Filtering. The **Delegation** tab shows Authenticated Users with Read only.

**Fix (either one):**

- Add APP01 to Lab Servers. Then **restart APP01**, or run `klist -li 0x3e7 purge` on APP01. A computer only sees new group memberships with a new Kerberos ticket, so `gpupdate` alone isn't enough. This catches many admins out.
- Or, if filtering by group wasn't intended, give Authenticated Users **Apply group policy** again.

**Rule:** To apply a GPO, a computer needs both **Read** and **Apply group policy**. Since the MS16-072 security update, computers must be able to read every GPO. Keep Authenticated Users or Domain Computers on Read even when you filter.

Reference: [MS16-072](https://support.microsoft.com/topic/ms16-072-description-of-the-security-update-for-group-policy-june-14-2016-3cf9032b-ea6d-0125-0159-f3b3ce146400).
