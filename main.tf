provider "aws" {
  alias = "region"
  region = "${var.region}"
}

############################################
#   S3

resource "aws_s3_bucket" "frontend-s3-bucket" {
    bucket = "${var.mdg-s3-frontend}"
    tags = {
        Name    = "FrontEndBucket"
    }
}

resource "aws_s3_bucket" "upload-s3-bucket" {
    bucket = "${var.mdg-s3-upload}"
    tags = {
        Name    = "VideoUploadBucket"
    }
}

resource "aws_s3_bucket_public_access_block" "upload-s3-bucket" {
  bucket = aws_s3_bucket.upload-s3-bucket.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "upload-s3-bucket" {
  bucket = aws_s3_bucket.upload-s3-bucket.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "AES256"
    }
  }
}


resource "aws_s3_bucket_versioning" "upload-s3-bucket" {
  bucket = aws_s3_bucket.upload-s3-bucket.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_cors_configuration" "upload-cors-config" {
  bucket = aws_s3_bucket.upload-s3-bucket.id

  cors_rule {
    allowed_headers = ["*"]
    allowed_methods = ["PUT"]
    allowed_origins = ["http://localhost:5173","https://${var.mdg-domain-name}.com"]
    expose_headers  = ["ETag"]
    max_age_seconds = 3000
  }
}

resource "aws_s3_bucket_notification" "upload_notification" {
  bucket = aws_s3_bucket.upload-s3-bucket.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.init-vid-processing-lambda.arn
    events              = ["s3:ObjectCreated:*"]
  }

  depends_on = [ aws_lambda_permission.allow-init-lambda-from-upload-bucket ]
}

resource "aws_s3_bucket" "processed-s3-bucket" {
    bucket = "${var.mdg-s3-processed}"
    tags = {
        Name    = "ProcessedVideoBucket"
    }
}

resource "aws_s3_bucket_public_access_block" "processed-s3-bucket" {
  bucket                  = aws_s3_bucket.processed-s3-bucket.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_cors_configuration" "cors-config" {
  bucket = aws_s3_bucket.processed-s3-bucket.id

  cors_rule {
    allowed_headers = ["*"]
    allowed_methods = ["GET"]
    allowed_origins = ["*"]
    expose_headers  = ["ETag"]
    max_age_seconds = 3000
  }
}

#################################################
#   VPC

resource "aws_vpc" "vpc" {
  tags = {
    Name = "${var.prefix}-vpc"
  }
  enable_dns_hostnames = true
  enable_dns_support   = true
  cidr_block = var.cidr

}

# Subnet

resource "aws_subnet" "private" {
  count = length(var.private-subnet-cidrs)
  vpc_id = aws_vpc.vpc.id
  cidr_block = cidrsubnet(aws_vpc.vpc.cidr_block, 2, count.index * 2)
  availability_zone = element(var.azs, count.index)

  tags = {
    Name = "Private-Subnet-${count.index}"
  }
}

resource "aws_subnet" "public" {
  count = length(var.public-subnet-cidrs)
  vpc_id = aws_vpc.vpc.id
  cidr_block = cidrsubnet(aws_vpc.vpc.cidr_block, 2, 1 + count.index * 2)
  availability_zone = element(var.azs, count.index)

  tags = {
    Name = "Public-Subnet-${count.index}"
  }
}

# Routing

resource "aws_route_table" "route-table" {
  vpc_id = aws_vpc.vpc.id

  # RDS will not connect to internet, so no need to have 
  # routing for outgoing
  tags = {
    Name = "rds-priv-rt"
  }
}

# Make an association for all private subnets
resource "aws_route_table_association" "rt" {
    count = length(var.private-subnet-cidrs)
    subnet_id = aws_subnet.private[count.index].id
    route_table_id = aws_route_table.route-table.id
}

resource "aws_db_subnet_group" "rds-subnet-group" {
  name = "${var.prefix}-rds-subnet-group"
  subnet_ids = [aws_subnet.private[0].id, aws_subnet.private[1].id]

  tags = {
    Name = "Private RDS Subnet Group"
  }
}

# Security

resource "aws_security_group" "lambda-security-group" {
  vpc_id = aws_vpc.vpc.id

  ingress {
    protocol  = -1
    self      = true
    from_port = 0
    to_port   = 0
  }

  egress {
    from_port   = 80
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.prefix}-lambda-security-group"
  }
}

resource "aws_security_group" "rdssecuritygroup" {
  name        = "rds_security_group"
  description = "Allow inbound traffic only for MYSQL and all outbound traffic"
  vpc_id      = aws_vpc.vpc.id

  
  ingress {
    description = "Allow Postgres"
    from_port = 5432
    to_port = 5432
    protocol = "tcp"
    security_groups = [aws_security_group.lambda-security-group.id]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port = 0
    to_port = 0
    protocol = "-1"
    cidr_blocks  = ["0.0.0.0/0"]
  }

  tags = {
    Name = "allow postgress"
  }
  depends_on = [ aws_vpc.vpc ]
}

#################################################
#   RDS

resource "aws_db_parameter_group" "postgres_ssl" {
  name = "postgres-enforce-ssl"
  family = "${var.db_engine}${var.db_version}"
  description = "Enforce SSL on postgres"

  parameter {
    name = "rds.force_ssl"
    value = "1"
  }
}

resource "aws_db_instance" "postgres" {
  allocated_storage      = var.db_storage
  db_name                = var.db_name
  db_subnet_group_name   = aws_db_subnet_group.rds-subnet-group.id
  engine                 = var.db_engine
  engine_version         = var.db_version
  instance_class         = var.db_instance
  username               = var.db_user
  manage_master_user_password = true
  vpc_security_group_ids = [aws_security_group.rdssecuritygroup.id]
  multi_az = var.multi-az
  iam_database_authentication_enabled = true

  #Encryption at rest
  storage_encrypted    = true
  # Enforce SSL in transit
  parameter_group_name = aws_db_parameter_group.postgres_ssl.name

  backup_retention_period = var.backup-retention-period
  backup_window = var.backup-window
  maintenance_window = var.maintenance-window
  publicly_accessible    = false
  skip_final_snapshot    = true

  depends_on = [ 
    aws_security_group.rdssecuritygroup,
    aws_vpc.vpc
   ]
}

locals {
  rds_secret_arn = aws_db_instance.postgres.master_user_secret[0].secret_arn
}

#################################################
#   API Gateway

resource "aws_api_gateway_rest_api" "api" {
  name = "${var.prefix}-api"
  description = "API Gateway for MDG"
}

# Signed upload video url  
resource "aws_api_gateway_resource" "upload-resource" {
    rest_api_id = aws_api_gateway_rest_api.api.id
    parent_id = aws_api_gateway_rest_api.api.root_resource_id
    path_part = "upload"
}

resource "aws_api_gateway_method" "upload-method" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.upload-resource.id
  http_method = "POST"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "upload-integration" {
  rest_api_id             = aws_api_gateway_rest_api.api.id
  resource_id             = aws_api_gateway_resource.upload-resource.id
  http_method             = aws_api_gateway_method.upload-method.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = "arn:aws:apigateway:${var.region}:lambda:path/2015-03-31/functions/${aws_lambda_function.gen-signed-upload-lambda.arn}/invocations"
}

resource "aws_lambda_permission" "allow-gateway-upload-lambda" {
  statement_id  = "${lower(var.prefix)}-allow-api-gateway-invoke-upload-lambda"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.gen-signed-upload-lambda.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.api.execution_arn}/*/*"
}

# API Deployment
resource "aws_api_gateway_deployment" "deployment" {
  depends_on  = [aws_api_gateway_integration.upload-integration]
  rest_api_id = aws_api_gateway_rest_api.api.id
   
   
  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.upload-resource.id,
      aws_api_gateway_method.upload-method.id,
      aws_api_gateway_integration.upload-integration.id
    ]))
  }
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_stage" "stage" {
  deployment_id = aws_api_gateway_deployment.deployment.id
  rest_api_id   = aws_api_gateway_rest_api.api.id
  stage_name    = "${var.prefix}-stage"

}


output "api_url" {
  description = "The URL of the API Gateway REST API"
  value       = "https://${aws_api_gateway_rest_api.api.id}.execute-api.${var.region}.amazonaws.com/dev/invoke"
}

#################################################
#   IAM Policies Setup

# Upload Lambda
resource "aws_iam_role" "signed-upload-lambda-role" {
  name = "${var.prefix}-signed-upload-lambda-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Principal = {
          Service = "lambda.amazonaws.com"
        },
        Action = "sts:AssumeRole"
      }
    ]
  })
}

resource "aws_iam_role_policy" "signed-upload-lambda-policy" {
  name   = "${var.prefix}-signed-upload-lambda-policy"
  role   = aws_iam_role.signed-upload-lambda-role.id
  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ],
        Resource = "*"
      },
      {
        Effect = "Allow",
        Action = [
          "s3:PutObject",
          "s3:ListBucket"
        ],
        Resource = [
          aws_s3_bucket.upload-s3-bucket.arn,
          "${aws_s3_bucket.upload-s3-bucket.arn}/*"
        ]
      }
    ]
  })
}

# Read-Only DB Lambda Roles 
resource "aws_iam_role" "lambda-db-role" {
  name = "${var.prefix}-lambda-db-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Principal = {
          Service = "lambda.amazonaws.com"
        },
        Action = "sts:AssumeRole"
      }
    ]
  })
}

# Attaches existing aws policy
resource "aws_iam_role_policy_attachment" "lambdavpc" {
  role = aws_iam_role.lambda-db-role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

data "aws_caller_identity" "current" {}

# IAM database authentication
resource "aws_iam_role_policy" "db_connect" {
  name = "${var.prefix}-db-connect"
  role = aws_iam_role.lambda-db-role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "rds-db:connect"
      Resource = "arn:aws:rds-db:${var.region}:${data.aws_caller_identity.current.account_id}:dbuser:${aws_db_instance.postgres.resource_id}/${var.db_user}"
    },
    {
        Effect = "Allow",
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ],
        Resource = "*"
      }]
  })
  depends_on = [ aws_db_instance.postgres ]
}

# Read-Write DB Lambda Role
resource "aws_iam_role" "basic-lambda" {
  name = "${var.prefix}-rw-db-lambda-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Principal = {
          Service = "lambda.amazonaws.com"
        },
        Action = "sts:AssumeRole"
      }
    ]
  })
}

resource "aws_iam_role_policy" "basic-log-policy" {
    name = "${var.prefix}-basic-log-policy"
    role = aws_iam_role.basic-lambda.id
    policy = jsonencode({
      Statement = [
          {
            Effect = "Allow",
            Action = [
            "logs:CreateLogGroup",
            "logs:CreateLogStream",
            "logs:PutLogEvents"
            ],
            Resource = "*"
          }]
      })
  }




############################################################
#     Lambda

resource "aws_lambda_function" "gen-signed-upload-lambda" {
  function_name = "${var.prefix}-generate-signed-upload"
  filename = "Lambda/sample.zip"
  role          = aws_iam_role.signed-upload-lambda-role.arn
  runtime = "python3.13"
  handler = "sample.lambda_handler"
  memory_size   = 1024
  timeout       = 30
  environment {
    variables = {
      DEST_BUCKET = aws_s3_bucket.upload-s3-bucket.bucket
      LAMBDA_REGION  = "${var.region}" 
      ALLOWED_ORIGINS = join(",", [
        "https://${var.mdg-domain-name}.com",
        "https://www.${var.mdg-domain-name}.com",
        "http://localhost:5173",
      ])
      ALLOWED_METHODS = "POST,OPTIONS"
    }
  }
}

resource "aws_lambda_function" "jwt-lambda" {
  function_name = "${var.prefix}-jwt"
  filename = "Lambda/sample.zip"
  role          = aws_iam_role.basic-lambda.arn
  runtime = "python3.13"
  handler = "sample.lambda_handler"
  memory_size   = 1024
  timeout       = 30
  environment {
    variables = {
      LAMBDA_REGION  = "${var.region}" 
      ALLOWED_ORIGINS = join(",", [
        "https://${var.mdg-domain-name}.com",
        "https://www.${var.mdg-domain-name}.com",
        "http://localhost:5173",
      ])
      ALLOWED_METHODS = "POST,OPTIONS"
    }
  }
}

resource "aws_lambda_function" "login-lambda" {
  function_name = "${var.prefix}-login"
  filename = "Lambda/sample.zip"
  role          = aws_iam_role.lambda-db-role.arn
  runtime = "python3.13"
  handler = "sample.lambda_handler"
  memory_size   = 1024
  timeout       = 30
  environment {
    variables = {
      DB_HOST = "${aws_db_instance.postgres.endpoint}"
      DB_PORT = 5432
      DB_NAME = "${var.db_name}"
      DB_USER = "${aws_db_instance.postgres.username}"
      LAMBDA_REGION  = "${var.region}" 
      ALLOWED_ORIGINS = join(",", [
        "https://${var.mdg-domain-name}.com",
        "https://www.${var.mdg-domain-name}.com",
        "http://localhost:5173",
      ])
      ALLOWED_METHODS = "POST,OPTIONS"
    }
  }

  vpc_config {
    subnet_ids = [aws_subnet.private[0].id, aws_subnet.private[1].id]
    security_group_ids = [aws_security_group.lambda-security-group.id]
  }

  depends_on = [ aws_db_instance.postgres ]
}

resource "aws_lambda_function" "sign-up-lambda" {
  function_name = "${var.prefix}-sign-up"
  filename = "Lambda/sample.zip"
  role          = aws_iam_role.lambda-db-role.arn
  runtime = "python3.13"
  handler = "sample.lambda_handler"
  memory_size   = 1024
  timeout       = 30
  environment {
    
    variables = {
      DB_HOST = "${aws_db_instance.postgres.endpoint}"
      DB_PORT = 5432
      DB_NAME = "${var.db_name}"
      DB_USER = "${aws_db_instance.postgres.username}"
      ALLOWED_ORIGINS = join(",", [
        "https://${var.mdg-domain-name}.com",
        "https://www.${var.mdg-domain-name}.com",
        "http://localhost:5173",
      ])
      ALLOWED_METHODS = "POST,OPTIONS"
    }
  }
  

   vpc_config {
    subnet_ids = [aws_subnet.private[0].id, aws_subnet.private[1].id]
    security_group_ids = [aws_security_group.lambda-security-group.id]
  }
  depends_on = [ aws_db_instance.postgres ]
}


resource "aws_lambda_function" "search-videos-lambda" {
  function_name = "${var.prefix}-search-videos"
  filename = "Lambda/sample.zip"
  role          = aws_iam_role.lambda-db-role.arn
  runtime = "python3.13"
  handler = "sample.lambda_handler"
  memory_size   = 1024
  timeout       = 30
  environment {
    variables = {
      DB_HOST = "${aws_db_instance.postgres.endpoint}"
      DB_PORT = 5432
      DB_NAME = "${var.db_name}"
      DB_USER = "${aws_db_instance.postgres.username}"
      LAMBDA_REGION  = "${var.region}" 
      ALLOWED_ORIGINS = join(",", [
        "https://${var.mdg-domain-name}.com",
        "https://www.${var.mdg-domain-name}.com",
        "http://localhost:5173",
      ])
      ALLOWED_METHODS = "POST,OPTIONS"
    }
  }
   vpc_config {
    subnet_ids = [aws_subnet.private[0].id, aws_subnet.private[1].id]
    security_group_ids = [aws_security_group.lambda-security-group.id]
  }
  
  depends_on = [ aws_db_instance.postgres ]
  
}


#################################################
#   Cloudfront


data "aws_iam_policy_document" "origin-bucket-policy" {
  statement {
    sid    = "AllowCloudFrontServicePrincipalReadWrite"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    actions = [
      "s3:GetObject"
    ]

    resources = [
      "${aws_s3_bucket.frontend-s3-bucket.arn}/*",
    ]

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.mdg-s3-dist.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "fe-s3-policy-cf" {
  bucket = aws_s3_bucket.frontend-s3-bucket.id
  policy = data.aws_iam_policy_document.origin-bucket-policy.json
}


data "aws_iam_policy_document" "processed-origin-bucket-policy" {
  statement {
    sid    = "AllowCloudFrontReadHLS"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    actions = [
      "s3:GetObject"
    ]

    resources = [
      "${aws_s3_bucket.processed-s3-bucket.arn}/*",
    ]

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.mdg-s3-dist.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "processed-s3-policy-cf" {
  bucket = aws_s3_bucket.processed-s3-bucket.id
  policy = data.aws_iam_policy_document.processed-origin-bucket-policy.json
}


locals {
  s3-origin-id  = "mdg_s3_origin"
  video-origin-id = "mdg_video_origin"
}

resource "aws_acm_certificate" "cert" {
  domain_name    = "${var.mdg-domain-name}.com"
  subject_alternative_names = ["${var.mdg-domain-name}.com"]
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# Route 53 records for cloudfront distribution aliases
resource "aws_route53_zone" "zone" {
  name = "${var.mdg-domain-name}.com"
}

resource "aws_route53_record" "mdg-record" {

  name            = tolist(aws_acm_certificate.cert.domain_validation_options)[0].resource_record_name
  records         = [tolist(aws_acm_certificate.cert.domain_validation_options)[0].resource_record_value]
  type            = tolist(aws_acm_certificate.cert.domain_validation_options)[0].resource_record_type
  zone_id         = aws_route53_zone.zone.zone_id
  ttl             = 300
  allow_overwrite = true
}

output "zone_name_servers" {
  value = aws_route53_zone.zone.name_servers
}

resource "aws_acm_certificate_validation" "cert-validation" {
  certificate_arn         = aws_acm_certificate.cert.arn
  validation_record_fqdns = [aws_route53_record.mdg-record.fqdn]
}

resource "aws_cloudfront_origin_access_control" "default" {
  name                                = "default-oac"
  origin_access_control_origin_type   = "s3"
  signing_behavior                    = "always"
  signing_protocol                    = "sigv4"
}

data "aws_cloudfront_cache_policy" "caching-optimized" {
  name = "Managed-CachingOptimized"
}

resource "aws_cloudfront_distribution" "mdg-s3-dist" {
  # Front End Bucket
  origin {
    domain_name                 = aws_s3_bucket.frontend-s3-bucket.bucket_regional_domain_name
    origin_access_control_id    = aws_cloudfront_origin_access_control.default.id
    origin_id                   = local.s3-origin-id
  }

  # Processed Video Bucket
  origin {
    domain_name                 = aws_s3_bucket.processed-s3-bucket.bucket_regional_domain_name
    origin_access_control_id    = aws_cloudfront_origin_access_control.default.id
    origin_id                   = local.video-origin-id
  }

  # Route to processed bucket 
  ordered_cache_behavior {
    path_pattern           = "/*"
    target_origin_id       = local.video-origin-id
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    viewer_protocol_policy = "redirect-to-https"
    compress               = true
    cache_policy_id        = data.aws_cloudfront_cache_policy.caching-optimized.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.video-cors.id
  }

  enabled             = true
  is_ipv6_enabled     = true
  default_root_object = "${var.frontend-root-object}"

  aliases             = ["${var.mdg-domain-name}.com"]

   default_cache_behavior {
    allowed_methods  = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = local.s3-origin-id

    forwarded_values {
      query_string = false

      cookies {
        forward = "none"
      }
    }
    
    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 0
    default_ttl            = 3600
    max_ttl                = 86400
  }

   restrictions {
    geo_restriction {
      restriction_type = "whitelist"
      locations        = ["US", "CA", "GB", "DE"]
    }
  }

  tags = {
    Environment = "phase1"
  }

  viewer_certificate {
    acm_certificate_arn = aws_acm_certificate_validation.cert-validation.certificate_arn
    ssl_support_method  = "sni-only"
    minimum_protocol_version = "${var.minTLS}"
  }
}


## Purely for testing locally
resource "aws_cloudfront_response_headers_policy" "video-cors" {
  name = "${var.prefix}-video-cors"

  cors_config {
    access_control_allow_credentials = false
    origin_override                  = true

    access_control_allow_headers {
      items = ["*"]
    }
    access_control_allow_methods {
      items = ["GET", "HEAD", "OPTIONS"]
    }
    access_control_allow_origins {
      items = ["http://localhost:5173", "https://${var.mdg-domain-name}.com"]
    }
  }
}

resource "aws_route53_record" "cloudfront_alias" {
  zone_id = aws_route53_zone.zone.zone_id
  name    = "www.${var.mdg-domain-name}.com"
  type    = "A"

  alias {
    name                   = aws_cloudfront_distribution.mdg-s3-dist.domain_name
    zone_id                = aws_cloudfront_distribution.mdg-s3-dist.hosted_zone_id
    evaluate_target_health = false
  }
}

resource "aws_route53_record" "cloudfront_alias_ipv6" {
  zone_id = aws_route53_zone.zone.zone_id
  name    = "www.${var.mdg-domain-name}.com"
  type    = "AAAA"

  alias {
    name                   = aws_cloudfront_distribution.mdg-s3-dist.domain_name
    zone_id                = aws_cloudfront_distribution.mdg-s3-dist.hosted_zone_id
    evaluate_target_health = false
  }
}

########################################################
#   Elemental Media Convert

resource "aws_media_convert_queue" "queue" {
    name   =  "${var.prefix}-media-convert-queue"
    pricing_plan = var.pricing-plan
    description = var.media-convert-description
}

resource "aws_iam_role" "media-convert-role" {
  name = "${var.prefix}-media-convert-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Principal = {
          Service = "mediaconvert.amazonaws.com"
        }
        Action = "sts:AssumeRole"
      }
    ]
  })
}


resource "aws_iam_role_policy" "media-convert-role-policy" {
  name   = "${var.prefix}-media-convert-policy"
  role   = aws_iam_role.media-convert-role.id
  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ],
        Resource = "*"
      },
      {
        Effect = "Allow",
        Action = [
          "s3:GetObject",
          "s3:ListBucket"
        ],
        Resource = [
          aws_s3_bucket.upload-s3-bucket.arn,
          "${aws_s3_bucket.upload-s3-bucket.arn}/*"
        ]
      },
       {
        Effect = "Allow",
        Action = [
          "s3:PutObject",
          "s3:ListBucket"
        ],
        Resource = [
          aws_s3_bucket.processed-s3-bucket.arn,
          "${aws_s3_bucket.processed-s3-bucket.arn}/*"
        ]
      }
    ]
  })
}

# Lambda for automatic processing

resource "aws_iam_role" "init-media-convert-lambda-role" {
  name = "${var.prefix}-init-media-convert-lambda-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Principal = {
          Service = "lambda.amazonaws.com"
        },
        Action = "sts:AssumeRole"
      }]
  })
}

resource "aws_iam_role_policy" "init-media-convert-lambda-policy" {
  name   = "${var.prefix}-init-media-convert-lambda-policy"
  role   = aws_iam_role.init-media-convert-lambda-role.id
  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ],
        Resource = "*"
      },
      {
        Effect = "Allow",
        Sid = "PassRole",
        Action = [
          "iam:PassRole"
        ],
        Resource = [
          aws_iam_role.media-convert-role.arn
        ],
        "Condition": {
          "StringEquals": { "iam:PassedToService": "mediaconvert.amazonaws.com" }
        }
      },
      {
        Effect = "Allow",
        Sid = "MediaConvertService",
        Action = [
          "mediaconvert:CreateJob",
          "mediaconvert:GetJob",
          "mediaconvert:DescribeEndpoints"
        ],
        Resource = [
          "*"
        ]
      },
      {
        Sid = "ReadUploads",
        Effect = "Allow",
        Action = "s3:GetObject",
        Resource = "arn:aws:s3:::mdg-s3-video-upload-bucket/*"
      },
      {
        Sid = "ListUploads",
        Effect = "Allow",
        Action = [
          "s3:ListBucket"
        ],
        Resource = [
          "${aws_s3_bucket.upload-s3-bucket.arn}",
        ]
      }
    ]
  })
}



resource "aws_lambda_function" "init-vid-processing-lambda" {
  function_name = "${var.prefix}-init-vid-process-lambda"
  filename = "${var.local-init-lambda-zip-path}"
  role          = aws_iam_role.init-media-convert-lambda-role.arn
  runtime = "python3.13"
  handler = "init-vid-process.lambda_handler"
  environment {
    variables = {
        DestinationBucket = "${aws_s3_bucket.processed-s3-bucket.bucket}"
        MediaConvertRole = "${aws_iam_role.media-convert-role.arn}"
        MediaConvertQueue = "${aws_media_convert_queue.queue.arn}"
        LAMBDA_REGION  = "${var.region}"    
        Application = "VOD"
    }
  }
}

resource "aws_lambda_permission" "allow-init-lambda-from-upload-bucket" {
  statement_id  = "AllowExecutionFromS3Bucket1"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.init-vid-processing-lambda.arn
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.upload-s3-bucket.arn
}