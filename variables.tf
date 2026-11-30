
variable "region" {
    description = "AWS MDG Region"
    type        = string
    default     = "us-east-1"
}

#   Website

variable "mdg-domain-name" {
    type =  string
    default = "mdgopenmat"
}
variable "mdg-cloudfront-policy" {
    type        = string
    default     = "mdg-cloudfront-s3-access-iam"
}

variable "minTLS" {
    type        =   string
    default = "TLSv1.2_2021"
}

variable "mdg-s3-frontend" {
    type        = string
    default     = "mdg-front-end-s3-bucket"
}

variable "frontend-root-object" {
    type        = string
    default     = "index.html"
}
variable "mdg-cloudfront-dist" {
    type        = string
    default     = "mdg-cloudfront-distribution"
}

#   Video Upload Process

variable "prefix" {
    description = "Prefix of variables for MDG"
    type = string
    default = "mdg"
}
variable "init-vid-processing-lambda" {
    type = string
    default = "mdg-init-video-processing-lambda"
}

variable "local-init-lambda-zip-path" {
    type = string
    default = "../Lambda/InitVidProcessLambda.zip"
}

variable "gen-video-upload-signed-lambda" {
    type = string   
    default = "mdg-gen-video-upload-signed-lambda"
}

variable "gen-video-stream-signed-lambda" {
    type = string
    default = "mdg-gen-video-stream-signed-lambda"
}

variable "lambda-run-role" {
    type = string
    default = "lambda-run-role"
}
variable "mdg-s3-upload" {
    type        = string
    default     = "mdg-s3-video-upload-bucket"
}

variable "mdg-s3-processed" { 
    type        = string
    default     = "mdg-s3-proccesed-video-bucket"
}

##################################
# Media Convert

variable "pricing-plan" {
    type       = string
    default = "ON_DEMAND"
} 

variable "media-convert-description" {
    type = string
    default = "Media Convert Queue for mdg video processing"
}

##################################
# VPC

variable "cidr" {
    type = string
    default = "172.20.0.0/24"
}

variable "public-subnet-cidrs" {
    type = list(string)
    default = ["172.20.0.0/26", "172.20.0.64/26"]
}

variable "private-subnet-cidrs" {
    type = list(string)
    default = ["172.20.0.128/26", "172.20.0.196/26"]
}

variable "azs" {
    type = list(string)
    default = ["us-east-1a", "us-east-1b"]
}

##################################
# RDS

variable db_instance {
    type = string
    default = "db.t4g.micro"
}

variable db_name { 
    type = string
    default = "mdg-postgres"
}

variable db_storage {
    type = number
    default = 20
}

variable db_engine {
    type = string
    default = "postgres"
}

variable db_version {
    type = string
    default = "14"
}

variable db_user {
    type = string
    default = "postgres_admin"
}
variable backup-retention-period {
    type = number
    default = 7
}

variable backup-window {
    type = string
    default = "05:00-06:00"       #   UTC; 12am-1am EST
}

variable maintenance-window {
    type = string
    default = "sun:07:00-sun:08:00"   #   UTC; 2am-3am EST
}

variable multi-az {
    type = bool
    default = false
}

