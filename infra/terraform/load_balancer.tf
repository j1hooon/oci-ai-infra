# Always Free Flexible Network Load Balancer (L4 TCP 80/443 passthrough)
# - Removes the 10 Mbps bandwidth cap of the L7 Flexible Load Balancer
# - Passes TLS (443) straight through to Caddy on Arm A1 for automatic HTTPS
# - Uses TCP health checks so HTTP->HTTPS redirects never mark backends unhealthy
resource "oci_network_load_balancer_network_load_balancer" "main" {
  compartment_id                 = var.compartment_ocid
  display_name                   = "${var.project_name}-nlb"
  subnet_id                      = oci_core_subnet.public_subnet.id
  network_security_group_ids     = [oci_core_network_security_group.lb.id]
  is_private                     = false
  is_preserve_source_destination = false
}

# Backend Set: HTTP (80) -> Caddy (ACME HTTP-01 challenge & HTTPS redirect)
resource "oci_network_load_balancer_backend_set" "arm_http" {
  network_load_balancer_id = oci_network_load_balancer_network_load_balancer.main.id
  name                     = "arm-http-bs"
  policy                   = "FIVE_TUPLE"
  # Keep false when backend is in a Private Subnet (NAT GW) with NSG-to-NSG rules
  # to avoid asymmetric return routing.
  is_preserve_source       = false

  health_checker {
    protocol           = "TCP"
    port               = 80
    interval_in_millis = 10000
    timeout_in_millis  = 3000
    retries            = 3
  }
}

# Backend Set: HTTPS (443) -> Caddy TLS termination
resource "oci_network_load_balancer_backend_set" "arm_https" {
  network_load_balancer_id = oci_network_load_balancer_network_load_balancer.main.id
  name                     = "arm-https-bs"
  policy                   = "FIVE_TUPLE"
  is_preserve_source       = false

  health_checker {
    protocol           = "TCP"
    port               = 443
    interval_in_millis = 10000
    timeout_in_millis  = 3000
    retries            = 3
  }
}

resource "oci_network_load_balancer_backend" "arm_http" {
  network_load_balancer_id = oci_network_load_balancer_network_load_balancer.main.id
  backend_set_name         = oci_network_load_balancer_backend_set.arm_http.name
  ip_address               = oci_core_instance.arm_main.private_ip
  port                     = 80
  weight                   = 1
}

resource "oci_network_load_balancer_backend" "arm_https" {
  network_load_balancer_id = oci_network_load_balancer_network_load_balancer.main.id
  backend_set_name         = oci_network_load_balancer_backend_set.arm_https.name
  ip_address               = oci_core_instance.arm_main.private_ip
  port                     = 443
  weight                   = 1
}

resource "oci_network_load_balancer_listener" "http" {
  network_load_balancer_id = oci_network_load_balancer_network_load_balancer.main.id
  name                     = "http-listener"
  default_backend_set_name = oci_network_load_balancer_backend_set.arm_http.name
  port                     = 80
  protocol                 = "TCP"
  tcp_idle_timeout         = var.nlb_tcp_idle_timeout
}

resource "oci_network_load_balancer_listener" "https" {
  network_load_balancer_id = oci_network_load_balancer_network_load_balancer.main.id
  name                     = "https-listener"
  default_backend_set_name = oci_network_load_balancer_backend_set.arm_https.name
  port                     = 443
  protocol                 = "TCP"
  tcp_idle_timeout         = var.nlb_tcp_idle_timeout
}
