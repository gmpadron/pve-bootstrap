# Generado por pve-bootstrap.sh desde el .env de @@SRV_ID@@ (@@GEN_DATE@@).
# Se rehace cada vez que guardas el servidor: no lo edites, cambia el .env.
# Tus propias variables, en variables.tf (o en otro .tf).

node_name      = "@@NODE_NAME@@"
nodes          = @@CLUSTER_NODES@@
pve_ip         = "@@PVE_IP@@"
prefix         = @@PREFIX@@
lan_gateway    = "@@GATEWAY@@"
dns_server     = "@@DNS@@"
admin_user     = "@@ADMIN_USER@@"
ssh_public_key = "@@SSH_PUB_KEY@@"
datastore      = "@@DATASTORE@@"
bridge         = "@@BRIDGE@@"
