# Runbook: TLS certificate expiring

**Alerts:** `CertificateExpiringSoon` (ticket, < 21 days), `CertificateExpiryCritical` (page, < 7 days),
`CertManagerCertificateNotRenewing`.

## Why it matters
An expired certificate is a full outage for every client that validates TLS (browsers,
mobile apps, service-to-service mTLS, WinRM over HTTPS used by Ansible and deploys).
It is also the most preventable outage there is.

## Triage
1. Which endpoint? `instance` label (blackbox probe target) or `namespace/name` (cert-manager).
2. Confirm from outside:
   ```bash
   echo | openssl s_client -connect host:443 -servername host 2>/dev/null | openssl x509 -noout -subject -issuer -enddate
   ```
   ```powershell
   Test-Endpoint -Uri https://host/ | Select-Object Uri, CertificateSubject, CertificateExpires, CertificateDaysLeft
   ```
3. Who issues it?
   - **cert-manager** (Kubernetes ingress): `kubectl describe certificate -n <ns> <name>`,
     then `kubectl get certificaterequest,order,challenge -n <ns>`. Typical causes: ACME HTTP-01
     challenge blocked by a NetworkPolicy/WAF, DNS-01 credentials expired, rate limits.
   - **Internal CA / AD CS** (IIS, WinRM, RabbitMQ, PostgreSQL): auto-enrollment GPO not applied,
     template permissions, or a manually issued cert nobody tracked.
   - **Commercial CA**: renewal is a purchase process - start immediately.

## Mitigation
- cert-manager: fix the challenge, then force renewal: `cmctl renew -n <ns> <name>`.
- IIS: import the new cert into `Cert:\LocalMachine\My`, rebind
  (`ansible-playbook playbooks/iis.yml -e iis_site_https_cert_thumbprint=<new>`), verify with `Test-Endpoint`.
- WinRM listener: rerun `windows_baseline` with the new thumbprint (`windows_baseline_winrm_cert_thumbprint`);
  the role replaces the listener only when the thumbprint differs.
- Keep the old cert until clients confirm the new chain (intermediate changes break old Java/.NET Framework clients).

## Prevention
Every TLS endpoint must be either cert-manager managed or in the blackbox probe list. A cert
that is in neither is invisible to this alert - add it when you find one.
