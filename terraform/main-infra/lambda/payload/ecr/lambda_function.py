import boto3

ecr_client = boto3.client('ecr')

def lambda_handler(event, context):
    ecr_client.describe_repositories()