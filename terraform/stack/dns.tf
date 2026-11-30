# TLS certificate and DNS record for site_name.
#
# With certificate_arn: the cert is used as-is and nothing here is created.
# DNS stays with your provider; the dns_record output says what to add.
#
# With route53_zone_id: Terraform requests the cert, proves ownership with
# DNS validation records in the zone, waits for it to be issued, and points
# site_name at the ALB.

locals {
  create_certificate = var.certificate_arn == null
  manage_dns         = var.route53_zone_id != null
}

resource "aws_acm_certificate" "site" {
  count             = local.create_certificate ? 1 : 0
  domain_name       = var.site_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# The cert covers one name, so there is exactly one validation record. A
# fixed count (rather than for_each over the validation options) keeps the
# plan valid before the cert exists.
resource "aws_route53_record" "cert_validation" {
  count = local.create_certificate ? 1 : 0

  zone_id         = var.route53_zone_id
  name            = one(aws_acm_certificate.site[0].domain_validation_options).resource_record_name
  type            = one(aws_acm_certificate.site[0].domain_validation_options).resource_record_type
  records         = [one(aws_acm_certificate.site[0].domain_validation_options).resource_record_value]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "site" {
  count                   = local.create_certificate ? 1 : 0
  certificate_arn         = aws_acm_certificate.site[0].arn
  validation_record_fqdns = aws_route53_record.cert_validation[*].fqdn
}

locals {
  certificate_arn = local.create_certificate ? aws_acm_certificate_validation.site[0].certificate_arn : var.certificate_arn
}

resource "aws_route53_record" "site" {
  count   = local.manage_dns ? 1 : 0
  zone_id = var.route53_zone_id
  name    = var.site_name
  type    = "A"

  alias {
    name                   = aws_lb.this.dns_name
    zone_id                = aws_lb.this.zone_id
    evaluate_target_health = true
  }
}
