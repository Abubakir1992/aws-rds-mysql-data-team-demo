# Data Team images
The database and column chart SVGs come from [Lucide 0.468.0](https://github.com/lucide-icons/lucide/tree/0.468.0/icons). See the exact upstream license in [assets](../assets/LUCIDE-LICENSE.txt). Lucide incorporates some Feather geometry; the [upstream MIT notice](../assets/FEATHER-LICENSE.txt) is included for those portions. There are no external browser dependencies or stock photos.

GitHub Actions validates the same Terraform and app used by the local build. When an authorized operator runs the guarded GitHub Actions sandbox deployment or applies locally, Terraform uploads the checked-in, allowlisted SVGs to an encrypted, private S3 bucket in the Data Team EC2 region. A normal build/check does not need AWS credentials or mutate AWS. There is no live CI deployment.

Browser -> HTTPS API Gateway -> web Lambda -> signed S3 HTTPS GetObject: the UI loads only two fixed same-origin image URLs, with no public S3 access. The S3 bucket denies non-TLS requests. The Data Team instance's own role can read only those two objects, over the same-region S3 gateway endpoint, and the bucket denies its reads outside that endpoint. AWS-owned package repositories are not restricted by our bucket policy. The other EC2 host has no image permission. Cognito and RDS remain independent of image reads.

After authorized sandbox apply, compare each HTTPS image response with the checked-in SVG, confirm signed-out lead/analytics requests still return 401, and via Session Manager run the command below on the **Data Team** instance using its role (fill in the private bucket name from `terraform output -raw ui_image_bucket`). Never use --no-verify-ssl.

```bash
aws s3api get-object --region us-west-2 --bucket BUCKET --key ui/database.svg /tmp/database.svg
sha256sum /tmp/database.svg
```

The same request without the instance role and an allowed TLS path should not have access. Plan/destroy the disposable sandbox according to the guarded runbook; do not test on the online stack.
