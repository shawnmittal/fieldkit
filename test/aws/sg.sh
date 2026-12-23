#!/usr/bin/env bash
# Print the id of one of the two test security groups in this region, creating it if needed.
#   sg.sh airgap   ssh in from this machine's public address and from members of the group;
#                  no way out except to the group itself (used for the offline runs)
#   sg.sh setup    ssh in from this machine's public address; all traffic out (set-up only)
set -euo pipefail
. "$(dirname "$0")/env.sh"
kind=${1:?usage: sg.sh airgap|setup}; name=fieldkit-test-$kind; vpc=$(default_vpc)
id=$(aws ec2 describe-security-groups --filters "Name=group-name,Values=$name" "Name=vpc-id,Values=$vpc" --query 'SecurityGroups[0].GroupId' --output text)
if [ "$id" = None ]; then
  id=$(aws ec2 create-security-group --group-name "$name" --description "fieldkit tests ($kind)" --vpc-id "$vpc" \
        --tag-specifications "ResourceType=security-group,Tags=[$TAGS]" --query GroupId --output text)
  me=$(curl -fsS -m 10 https://checkip.amazonaws.com)
  aws ec2 authorize-security-group-ingress --group-id "$id" --ip-permissions "IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=$me/32}]" > /dev/null
  if [ "$kind" = airgap ]; then
    aws ec2 authorize-security-group-ingress --group-id "$id" --ip-permissions "IpProtocol=tcp,FromPort=22,ToPort=22,UserIdGroupPairs=[{GroupId=$id}]" > /dev/null
    aws ec2 revoke-security-group-egress --group-id "$id" --ip-permissions 'IpProtocol=-1,IpRanges=[{CidrIp=0.0.0.0/0}]' > /dev/null
    aws ec2 authorize-security-group-egress --group-id "$id" --ip-permissions "IpProtocol=-1,UserIdGroupPairs=[{GroupId=$id}]" > /dev/null
  fi
fi
echo "$id"
