# Sync — Personal data inventory (CNDP, loi 09-08)

This file is the personal data inventory behind rule G8. Filing the CNDP declaration is the company's duty; Sync supplies this list.

## What is kept

| Data | Purpose | Seen by | Kept | Where |
|---|---|---|---|---|
| User name | sign-in, accountability | all roles | 10 years (audit) | `core.app_user`, `core.audit_log` |
| User email | sign-in, accountability | Sysadmin; Auditor, in the audit trail | 10 years (audit) | `core.app_user`, `core.audit_log` |
| User IP, browser | security evidence | Auditor, Sysadmin | audit rows: 10 years; sessions: 90 days after end | `core.audit_log`, `core.session` |
| User id in technical logs | linking errors to a person | Sysadmin | 90 days | `ops.tech_log` |
| Individual customer name, address | invoicing | Accountant, Finance manager, Auditor | 10 years | `core.party` |
| Party contact person, email, phone | invoicing, reminders | Accountant, Finance manager, Auditor | 10 years | `core.party` |
| Bank RIB (company accounts only) | bank reconciliation | books readers | 10 years | `bank.account` |

## What is never kept

- National ID (CIN), birth date, free notes about individuals.
- Plain passwords or plain refresh tokens (only bcrypt and SHA-256 hashes).
- Request query strings, headers other than the user agent, SQL statement text (technical log redaction, P6).

## Rights

| Right | How |
|---|---|
| Access | Finance manager exports `party_data` (F11) |
| Rectification | party edit, audited before/after |
| Erasure | refused while the 10-year accounting retention runs; the message says so |

## Backups

Dumps contain every table above, including password and refresh-token hashes. They are encrypted to a key whose private half is kept off the machine, in files of mode 0600 under `backups/`. Copying them off the machine is the operator's duty in v1 (P5).
