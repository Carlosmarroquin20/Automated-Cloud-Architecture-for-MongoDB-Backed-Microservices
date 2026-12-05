output "app_security_group_id" {
  description = "Identifier of the application security group."
  value       = aws_security_group.app.id
}

output "instance_profile_name" {
  description = "Name of the instance profile attached to the application host."
  value       = aws_iam_instance_profile.instance.name
}

output "instance_role_permissions_boundary" {
  description = "Permissions boundary of the instance role, or null."
  value       = aws_iam_role.instance.permissions_boundary
}

output "ingress_ports" {
  description = "Ports open for ingress on the application security group."
  value       = [for rule in aws_security_group.app.ingress : rule.from_port]
}
