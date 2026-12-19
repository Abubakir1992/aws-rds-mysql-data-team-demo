# Motohaus synthetic contact viewer (Data Team demo)

Read-only test viewer for the separate Motohaus personal fixture API. It never touches the deployed Motohaus site, the existing Data Team site, the shared database, or any employer files. Never enter a real name, phone number, email or other private information. The only local credential is a public, loopback-only synthetic reader token accepted by the separate Moto fixture backend; no development token is uploaded to AWS.

## Windows: exercise the two projects locally

1. Start the **Motohaus synthetic contact backend** using its local instructions. It listens on `http://127.0.0.1:8765`, accepts only local fixture test tokens, and allows the local viewer origin `http://127.0.0.1:8766`. Open the Motohaus fixture writer and submit a fictional display name, phone from `+1 202 555 0100`–`0199`, and a synthetic address such as `sample@example.test`. The writer and reader tokens are distinct.
2. From the Data Team clone in a second PowerShell window:

   ```powershell
   Set-Location .\moto-test-viewer
   py -3 .\serve.py --development --fixture-token local-fixture-reader
   ```

3. Open **http://127.0.0.1:8766/** exactly. While signed out the table is blank and no request goes to the contact API. Click **Load local fictional records**, confirm the submitted row, then **Clear records**. Sign out or stop both servers with Ctrl+C. Do not use either local token on AWS.

The local viewer reads the Moto backend; it does not store a second copy of the data. AWS access uses a separate public Cognito app client, Authorization Code with PKCE, short-lived access token in memory, and backend reader-group checks. A client ID is public metadata, not a credential. A page refresh loses the in-memory session. Logs contain only status codes and viewer startup mode, not the request URL, OAuth code, access token or fixture fields.

## Authorized disposable AWS test only

This is a **separate Terraform root**, not a module installed by the existing repo's main Terraform directory. Do not run Terraform in the live root or point at a live backend. Use a fresh state and unique project tag, and save inputs in an ignored privately kept `sandbox.tfvars`:

```hcl
account_id             = "123456789012" # replace with the verified personal sandbox account
region                 = "us-west-2"
project                = "mtview-demo123" # choose a unique value
moto_api_origin        = "https://EXAMPLE.execute-api.us-east-1.amazonaws.com"
moto_cognito_origin    = "https://EXAMPLE.auth.us-east-1.amazoncognito.com"
moto_cognito_client_id = "EXAMPLE"
```

Use only output metadata from the separate **Moto test** fixture stack, never the live API. Register **http://localhost:8766/** exactly for Cognito callbacks and sign-out (test-only loopback exception), and allow **http://localhost:8766** as the exact AWS test API CORS origin. The API and Cognito stay HTTPS. The server only binds instance loopback; AWS Systems Manager tunnels through AWS connections. The browser's only plaintext HTTP hops are loopback on the local computer and on the instance. No public contacts, ingress rule to the instance, public IP, internet gateway, or SSH exists. The only inbound security-group rule is HTTPS to the private endpoints from the viewer instance. EC2 reads only tracked S3 objects over its S3 gateway endpoint and publishes status-only CloudWatch logs through a private interface endpoint. S3's private bucket policy rejects non-TLS access and role reads without that endpoint.

This root creates one small EC2 instance with encrypted EBS, private encrypted S3 objects and bucket, a free S3 gateway endpoint, and **three metered interface endpoints** (SSM, SSM Messages, CloudWatch Logs; each billed per AZ-hour plus data). The EC2 instance, EBS, S3 and CloudWatch may also bill while allocated; an optional regional customer KMS key incurs key/operation charges. Use a short test window and promptly destroy verified sandbox state; no cost cap is set. No RDS, data copy, EFS, Lambda, or public DNS is created here. An optional already-authorized `customer_kms_key_arn` sets the key for EBS, S3 object/default encryption, and CloudWatch. On a fresh sandbox check EC2 grant access, exact CloudWatch Logs group encryption permissions and S3 access conditions first; the code never alters key policies or creates keys.

From the isolated root, verify `aws sts get-caller-identity --query Account --output text`, run `terraform init` and `terraform plan -var-file=sandbox.tfvars -out=viewer.tfplan`. Inspect for only creates in this isolated root. After approval, apply the exact saved plan. Once EC2 is registered Online in Systems Manager and the instance boot completes, run using AWS CLI and the Session Manager plugin:

```powershell
$id = terraform output -raw instance_id
aws ssm start-session --region us-west-2 --target $id --document-name AWS-StartPortForwardingSession --parameters portNumber=8766,localPortNumber=8766
```

Replace the region if you set a different sandbox region. Stop the local dev server first because it uses the same port. Open **http://localhost:8766/**, verify signed-out blank, fixture-reader sign-in, actual synthetic rows, and sign-out cleanup. A writer-only account must not be able to fetch or display records. Prove the instance read the S3 files through the gateway and that CloudWatch has status-only events; confirm no public IP. End the tunnel, review a `terraform plan -destroy -var-file=sandbox.tfvars -out=viewer-destroy.tfplan` containing only your disposable resources, and apply exactly that plan. Verify local state is empty. Keep the AWS contact endpoint and Cognito app client sandbox separate from live services.

[SSM port forwarding](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-sessions-start.html) · [Cognito localhost callback exception](https://docs.aws.amazon.com/cognito/latest/developerguide/user-pool-settings-client-apps.html) · [AWS PrivateLink pricing](https://aws.amazon.com/privatelink/pricing/).

## Checks

Run `bash check.sh` in WSL/Linux or run `terraform init -backend=false`, `terraform validate`, `terraform test`, `py -3 -m unittest discover -s tests -p 'test_*.py'` and `node --test tests/viewer.test.mjs` in PowerShell. GitHub Actions runs both Terraform versions without credentials. Mock tests validate the Terraform shape only; they do not prove a live sign-in, endpoint boot, IAM grants, CloudWatch delivery, or sandbox teardown.
