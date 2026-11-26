# Always Free Flexible Load Balancer (locked at 10 Mbps min/max)
resource "oci_load_balancer_load_balancer" "main" {
  compartment_id             = var.compartment_ocid
  display_name               = "${var.project_name}-lb"
  shape                      = "flexible"
  subnet_ids                 = [oci_core_subnet.public_subnet.id]
  network_security_group_ids = [oci_core_network_security_group.lb.id]
  is_private                 = false

  shape_details {
    minimum_bandwidth_in_mbps = 10
    maximum_bandwidth_in_mbps = 10
  }
}

resource "oci_load_balancer_backend_set" "arm_http" {
  load_balancer_id = oci_load_balancer_load_balancer.main.id
  name             = "arm-http-backend-set"
  policy           = "ROUND_ROBIN"

  health_checker {
    protocol          = "HTTP"
    port              = 80
    url_path          = "/"
    return_code       = 200
    interval_ms       = 10000
    timeout_in_millis = 3000
    retries           = 3
  }
}

resource "oci_load_balancer_backend" "arm_main" {
  load_balancer_id = oci_load_balancer_load_balancer.main.id
  backendset_name  = oci_load_balancer_backend_set.arm_http.name
  ip_address       = oci_core_instance.arm_main.private_ip
  port             = 80
  weight           = 1
}

resource "oci_load_balancer_listener" "http" {
  load_balancer_id         = oci_load_balancer_load_balancer.main.id
  name                     = "http-listener"
  default_backend_set_name = oci_load_balancer_backend_set.arm_http.name
  port                     = 80
  protocol                 = "HTTP"
}

# Note: To enable HTTPS (443) termination on the LB, create an
# oci_load_balancer_certificate (or OCI Certificates) and attach an
# oci_load_balancer_listener on port 443 with ssl_configuration.
