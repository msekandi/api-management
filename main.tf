#############################################
# TERRAFORM CORE CONFIGURATION
#############################################

terraform {
  # Minimum Terraform version required
  required_version = ">= 1.6"

  # Remote backend configuration for storing Terraform state
  backend "s3" {
    bucket         = "musa-api-practise-tfstate-001"   # S3 bucket storing state file
    key            = "api-lab/dev/terraform.tfstate"   # Path inside bucket (env scoped)
    region         = "us-east-1"                       # Region where bucket exists
    dynamodb_table = "terraform-locks"                 # DynamoDB table for state locking
    encrypt        = true                              # Enable SSE encryption for state
  }

  # Required providers definition
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

#############################################
# AWS PROVIDER CONFIGURATION
#############################################

provider "aws" {
  region = var.aws_region   # Region injected from variables

  # Default tags automatically applied to ALL AWS resources
  default_tags {
    tags = {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "Terraform"
    }
  }
}

#############################################
# DYNAMODB TABLE — APPLICATION DATA LAYER
#############################################

resource "aws_dynamodb_table" "items" {
  # Table name constructed dynamically per environment
  name         = "${var.project_name}-items-${var.environment}"

  # On-demand capacity (no need to manage read/write units)
  billing_mode = "PAY_PER_REQUEST"

  # Primary key definition
  hash_key     = "itemId"

  attribute {
    name = "itemId"
    type = "S"
  }

  # Enable Point-In-Time Recovery (disaster recovery best practice)
  point_in_time_recovery {
    enabled = true
  }

  # Prevent accidental deletion in production
  deletion_protection_enabled = true
}

#############################################
# IAM ROLE FOR LAMBDA EXECUTION
#############################################

# Trust policy allowing Lambda service to assume this role
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# IAM role used by Lambda runtime
resource "aws_iam_role" "lambda_exec" {
  name               = "api-lab-lambda-exec-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

# Attach AWS managed policy for CloudWatch logging
resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Attach AWS managed policy for DynamoDB access (lab simplification)
resource "aws_iam_role_policy_attachment" "lambda_dynamodb" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess"
}

#############################################
# LAMBDA FUNCTION — APPLICATION BUSINESS LOGIC
#############################################

resource "aws_lambda_function" "items" {
  function_name = "api-lab-items-dev"

  # Lambda deployment package location
  filename         = "${path.module}/dist/items.zip"

  # Hash ensures Lambda updates only when code changes
  source_code_hash = filebase64sha256("${path.module}/dist/items.zip")

  handler = "items_handler.handler"
  runtime = "python3.12"

  # Execution role providing permissions
  role = aws_iam_role.lambda_exec.arn

  memory_size = 256
  timeout     = 10

  # Environment variables passed to runtime
  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.items.name
    }
  }

  # Enable AWS X-Ray tracing for observability
  tracing_config {
    mode = "Active"
  }

  # Ensure IAM policies exist before Lambda creation
  depends_on = [
    aws_iam_role_policy_attachment.lambda_logs,
    aws_iam_role_policy_attachment.lambda_dynamodb
  ]
}

#############################################
# API GATEWAY — PUBLIC REST API LAYER
#############################################

# Root REST API container
resource "aws_api_gateway_rest_api" "main" {
  name        = "api-lab-rest-api"
  description = "Items API"
}

# /items resource path
resource "aws_api_gateway_resource" "items" {
  rest_api_id = aws_api_gateway_rest_api.main.id
  parent_id   = aws_api_gateway_rest_api.main.root_resource_id
  path_part   = "items"
}
#############################################
# /items/{itemId} resource
#############################################

resource "aws_api_gateway_resource" "item_id" {
  rest_api_id = aws_api_gateway_rest_api.main.id
  parent_id   = aws_api_gateway_resource.items.id
  path_part   = "{itemId}"
}

# GET /items method definition
resource "aws_api_gateway_method" "get_items" {
  rest_api_id   = aws_api_gateway_rest_api.main.id
  resource_id   = aws_api_gateway_resource.items.id
  http_method   = "GET"
  authorization = "NONE"   # Public endpoint (no auth yet)
}

#############################################
# POST /items — create new item
#############################################

resource "aws_api_gateway_method" "post_items" {
  rest_api_id   = aws_api_gateway_rest_api.main.id
  resource_id   = aws_api_gateway_resource.items.id
  http_method   = "POST"
  authorization = "NONE"
}
#############################################
# DELETE /items/{itemId}
#############################################

resource "aws_api_gateway_method" "delete_item" {
  rest_api_id   = aws_api_gateway_rest_api.main.id
  resource_id   = aws_api_gateway_resource.item_id.id
  http_method   = "DELETE"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "delete_item" {
  rest_api_id             = aws_api_gateway_rest_api.main.id
  resource_id             = aws_api_gateway_resource.item_id.id
  http_method             = aws_api_gateway_method.delete_item.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.items.invoke_arn
}

resource "aws_api_gateway_integration" "post_items" {
  rest_api_id             = aws_api_gateway_rest_api.main.id
  resource_id             = aws_api_gateway_resource.items.id
  http_method             = aws_api_gateway_method.post_items.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.items.invoke_arn
}


# Lambda proxy integration
resource "aws_api_gateway_integration" "get_items" {
  rest_api_id             = aws_api_gateway_rest_api.main.id
  resource_id             = aws_api_gateway_resource.items.id
  http_method             = aws_api_gateway_method.get_items.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.items.invoke_arn
}

#############################################
# API DEPLOYMENT & STAGE (VERSIONING)
#############################################

resource "aws_api_gateway_deployment" "v1" {
  rest_api_id = aws_api_gateway_rest_api.main.id

  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_integration.get_items.id,
      aws_api_gateway_integration.post_items.id,
      aws_api_gateway_integration.delete_item.id
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }
}
#############################################
# API STAGE (versioned endpoint)
#############################################

resource "aws_api_gateway_stage" "v1" {
  rest_api_id   = aws_api_gateway_rest_api.main.id
  deployment_id = aws_api_gateway_deployment.v1.id
  stage_name    = "v1"

  lifecycle {
    create_before_destroy = true
  }
}
#############################################
# LAMBDA RESOURCE-BASED POLICY
# Allows API Gateway to invoke the function
#############################################

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.items.function_name
  principal     = "apigateway.amazonaws.com"

  # Allow any method/resource in this API to call Lambda
  source_arn = "${aws_api_gateway_rest_api.main.execution_arn}/*/*"
}
