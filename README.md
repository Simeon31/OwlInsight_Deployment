# OwlInsight on one AWS server

Runs the web client, gateway, login (Keycloak) and the English and Java services with Docker Compose on one server in
Stockholm. The language models run on Amazon Bedrock, also in Stockholm, and the analyses are stored in MongoDB Atlas.

Meant for a small test group during about one month. **These files have not been run yet.**

| File | Purpose |
|---|---|
| `server.yaml` | The AWS server, its address, firewall and permissions (CloudFormation) |
| `budget.json` | The cost alert |
| `docker-compose.yml`, `Caddyfile`, `keycloak/realm.json` | What runs on the server |
| `deploy.sh`, `add-user.sh` | Update the site, create accounts |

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

./deploy.sh            # builds and starts the main branch, then checks that it answers
./deploy.sh ingest     # once: indexes the grammar book and the Java documentation; takes a while
./add-user.sh anna     # creates an account and prints a one-time password
```

## Everyday use

| Task | Command |
|---|---|
| Update after merging to `main` | `./deploy.sh` |
| Try another branch | `./deploy.sh <branch>` |
| Go back | Revert the change on `main`, then `./deploy.sh` |
| Logs | `docker compose logs -f english` |
| Memory in use | `docker stats --no-stream` and `free -h` |
| Stop or start the server (your computer) | `aws ec2 stop-instances --instance-ids <id> --profile owlinsight`, or `start-instances` |

While the server is stopped, only the disk and the address cost money (about $0.25 a day). The site starts again by itself.
An update interrupts the site for a short time. Running analyses get 90 seconds to finish.

The Keycloak admin console is not public. With the [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
on your computer, open a tunnel and go to <http://localhost:8180/admin>:

```
aws ssm start-session --target <id> --document-name AWS-StartPortForwardingSession --parameters portNumber=8180,localPortNumber=8180 --profile owlinsight
```

## When the test ends

1. `aws cloudformation delete-stack --stack-name owlinsight --profile owlinsight`: removes the server, its address and the accounts.
2. Delete the Atlas cluster: removes the submitted texts.
3. `aws budgets delete-budget --account-id <account> --budget-name owlinsight-credit --profile owlinsight`
