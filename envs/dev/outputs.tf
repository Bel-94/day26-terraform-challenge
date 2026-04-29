output "alb_dns_name" {
  value       = module.alb.alb_dns_name
  description = "ALB DNS name — open this URL in your browser to verify the deployment"
}

output "asg_name" {
  value       = module.asg.asg_name
  description = "Auto Scaling Group name"
}
