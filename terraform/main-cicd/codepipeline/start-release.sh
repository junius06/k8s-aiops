#!/bin/sh
set -eu
account=$(aws sts get-caller-identity --region "$PIPELINE_REGION" --query Account --output text)
if [ "$account" != "$PIPELINE_ACCOUNT" ]; then
  echo "AWS CLI account does not match the pipeline account" >&2
  exit 1
fi
token=$(printf '%s' "$PIPELINE_NAME:$RELEASE_VERSION:$RELEASE_COMMIT" | sha256sum | cut -d' ' -f1)
aws codepipeline start-pipeline-execution --region "$PIPELINE_REGION" --name "$PIPELINE_NAME" \
  --client-request-token "$token" \
  --variables "name=ReleaseVersion,value=$RELEASE_VERSION" "name=ReleaseCommit,value=$RELEASE_COMMIT" \
  --source-revisions "actionName=Source,revisionType=COMMIT_ID,revisionValue=$RELEASE_COMMIT" --query pipelineExecutionId --output text
