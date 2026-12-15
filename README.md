# OwlInsight on one AWS server

Runs the web client, gateway, login (Keycloak) and the English and Java services with Docker Compose on one server in
Stockholm. The language models run on Amazon Bedrock, also in Stockholm, and the analyses are stored in MongoDB Atlas.

Meant for a small test group during about one month. Live at <https://owlinsight.duckdns.org> since 15 December 2026.

| File | Purpose |
|---|---|
| `server.yaml` | The AWS server, its address, firewall and permissions (CloudFormation) |
| `budget.json` | The cost alert |
| `docker-compose.yml`, `Caddyfile`, `keycloak/realm.json` | What runs on the server |
| `deploy.sh`, `add-user.sh` | Run releases on the server, create accounts |
| `.github/workflows/release.yml` | The release pipeline that every OwlInsight repository calls |
| `.github/workflows/ci.yml`, `deploy.yml` | This repository's checks and releases; releasing an earlier commit by hand |

## Cost

About $81 for a full month: server $74, disk $3, address $4. AI adds about $2.60 per 1,000 analyses. It comes out of the
$100 credit. **When the credit is used up, AWS closes the account**, so create the server shortly before the test, and
check the credit now and then:

```
aws freetier get-account-plan-state --profile owlinsight
```

## 1. Create the server (on your computer, in this folder)

If a command says that the session has expired, run `aws login --profile owlinsight` first.

```
aws ssm get-parameter --name /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id --query Parameter.Value --output text --profile owlinsight
aws cloudformation create-stack --stack-name owlinsight --template-body file://server.yaml --capabilities CAPABILITY_IAM --parameters ParameterKey=ImageId,ParameterValue=<result of the first command> --profile owlinsight
aws cloudformation wait stack-create-complete --stack-name owlinsight --profile owlinsight
aws cloudformation describe-stacks --stack-name owlinsight --query "Stacks[0].Outputs" --output table --profile owlinsight
```

Costs start now. The last command shows the server's public address and ID.

Set the cost alert, with your account ID and e-mail address. It starts again at zero each calendar month, so add the
months up yourself.

```
aws budgets create-budget --account-id <account> --budget file://budget.json --notifications-with-subscribers "Notification={NotificationType=ACTUAL,ComparisonOperator=GREATER_THAN,Threshold=40},Subscribers=[{SubscriptionType=EMAIL,Address=<email>}]" "Notification={NotificationType=ACTUAL,ComparisonOperator=GREATER_THAN,Threshold=75},Subscribers=[{SubscriptionType=EMAIL,Address=<email>}]" --profile owlinsight
```

## 2. Prepare the address and the database

- **Address:** point a (sub)domain at the server's public address with an A record.
- **MongoDB:** create a new free Atlas cluster in an EU region, and allow only the server's public address. Free clusters
  hold 0.5 GB and 3 search indexes; OwlInsight needs 2.

## 3. Install

Open a shell on the server: AWS console > EC2 > Instances > select `owlinsight` > Connect > Session Manager. Then:

```bash
sudo -iu ubuntu
cloud-init status --wait      # must say "done"
cd /opt/owlinsight
git clone https://github.com/Simeon31/OwlInsight_Client.git
git clone https://github.com/Simeon31/Owlinsight_API_Gateway.git OwlInsight_API_Gateway
git clone https://github.com/Simeon31/OwlInsight_English_Language_Service.git
git clone https://github.com/Simeon31/OwlInsight_Java_Language_Analysis_Service.git OwlInsight_Java_Language_Service
git clone https://github.com/Simeon31/OwlInsight_Deployment.git
cd OwlInsight_Deployment
cp .env.example .env && chmod 600 .env && nano .env

docker compose up -d   # starts the latest images published from main
./deploy.sh ingest     # once: indexes the grammar book and the Java documentation; takes a while
./add-user.sh anna     # creates an account and prints a one-time password
```

## 4. Releases (CI/CD)

Every repository runs the same stages. A pull request runs stages 1–4; a merge to `main` runs all of them.

| Stage | What it checks or does |
|---|---|
| 1. Build and test | Unit and integration tests, test coverage (JaCoCo; shown on the run's summary page). Client: formatting, audit of production dependencies, tests, build |
| 2. Code scanning | CodeQL; results in the repository's Security tab |
| 3. Dependency review | Pull requests only: fails when a change adds a dependency with a known high or critical vulnerability |
| 4. Image | Builds the container image and scans it with Trivy; fails on critical vulnerabilities that have a fix |
| 5. Publish | `main` only: pushes `ghcr.io/simeon31/owlinsight-<service>:<commit>` with an SBOM and build provenance |
| 6. Deploy | `main` only, **after your approval**: runs that image on the server, waits until it is healthy, checks the site from outside |

Deploy reaches the server without SSH or stored keys: GitHub gets short-lived AWS credentials (OIDC) for a role that may
only start the `owlinsight-deploy` command on this server. That command runs `deploy.sh`, which:

- runs one release at a time, also when several repositories release together;
- **rolls back by itself** when the new version does not become healthy or the site stops answering;
- records each release in `releases.log` and the version running per service in `.env` (`<SERVICE>_TAG`).

Releasing a service restarts only that service: about 30 seconds for the client and gateway, up to 2 minutes for the
English and Java services. Running analyses get 90 seconds to finish.

Changes to this repository (compose file, Caddyfile, realm) are released the same way when merged to `main`.
Dependabot proposes updates for dependencies, base images and actions every week.

### One-time setup

1. **AWS:** update the stack with the new template. It adds the GitHub trust link, the deploy role and the deploy
   command; the server itself is not changed or restarted. Use the ImageId the stack already has:
   ```
   aws cloudformation update-stack --stack-name owlinsight --template-body file://server.yaml --capabilities CAPABILITY_IAM --parameters ParameterKey=ImageId,UsePreviousValue=true ParameterKey=InstanceType,UsePreviousValue=true --profile owlinsight
   aws cloudformation wait stack-update-complete --stack-name owlinsight --profile owlinsight
   aws cloudformation describe-stacks --stack-name owlinsight --query "Stacks[0].Outputs[?OutputKey=='DeployRoleArn'].OutputValue" --output text --profile owlinsight
   ```
2. **GitHub, in each of the five repositories** (Settings):
   - *Environments* > New environment `production`: tick **Required reviewers** and add yourself; under
     *Deployment branches and tags* choose **Selected branches** and add `main`; add the secret
     `AWS_DEPLOY_ROLE_ARN` with the value from step 1.
   - *Rules* > *Rulesets* > New branch ruleset for `main`: require a pull request, and require the status checks
     `test` (client: `build`) and `codeql` to pass. Block force pushes.
   - *Code security*: turn on Dependabot alerts and security updates.
3. **First release, in this order** (the server still runs the old `deploy.sh`, and the images do not exist yet):
   1. Merge this repository's pull request. Its *release* job waits for approval: **reject it** this once.
   2. Merge the four services' pull requests. Each publishes its image, then waits for approval. Don't approve yet.
   3. Open each new package on GitHub (profile > Packages) and check that it is **Public**: the server downloads the
      images without logging in.
   4. On the server, take the new files:
      ```bash
      cd /opt/owlinsight/OwlInsight_Deployment && git pull --ff-only
      ```
   5. Approve the four waiting deployments, one after another. Then check with `./deploy.sh status`.

   The four source folders next to this one are no longer used and can be deleted afterwards.

## Everyday use

| Task | How |
|---|---|
| Release a change | Merge its pull request; approve the waiting deployment in the run (Actions tab) |
| Release an earlier commit, or redeploy | This repository > Actions > *Deploy a published commit* > Run workflow |
| Go back to the previous version | On the server: `./deploy.sh rollback <service>` |
| See what runs | On the server: `./deploy.sh status` |
| Logs | `docker compose logs -f english` |
| Memory in use | `docker stats --no-stream` and `free -h` |
| Stop or start the server (your computer) | `aws ec2 stop-instances --instance-ids <id> --profile owlinsight`, or `start-instances` |

While the server is stopped, only the disk and the address cost money (about $0.25 a day). The site starts again by itself.
A release waiting while the server is stopped fails with "The server is not running"; start it and re-run the job.

The Keycloak admin console is not public. With the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
on your computer, open a tunnel and go to <http://localhost:8180/admin>:

```
aws ssm start-session --target <id> --document-name AWS-StartPortForwardingSession --parameters portNumber=8180,localPortNumber=8180 --profile owlinsight
```

## When the test ends

1. `aws cloudformation delete-stack --stack-name owlinsight --profile owlinsight`: removes the server, its address and the accounts.
2. Delete the Atlas cluster: removes the submitted texts.
3. `aws budgets delete-budget --account-id <account> --budget-name owlinsight-credit --profile owlinsight`
