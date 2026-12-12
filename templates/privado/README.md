# Carpeta privada

Todo lo que hay aquí está en `.gitignore`: **nada se sube a git** (salvo este
README). Es donde van los archivos sensibles y las descargas.

```
privado/
├── certs/                       ← tus certificados, para todos los servidores
│   ├── fullchain.pem            (certificado + cadena)
│   └── privkey.pem              (clave privada, ¡secreta!)
├── iso/
│   └── proxmox-ve_*.iso         ← ISO oficial (la descarga el script)
└── NN-nombre/                   ← una carpeta por servidor (00-pve01, 01-pve02...)
    ├── proxmox-auto-*.iso       ← su ISO automática
    ├── certs/                   ← opcional: si este servidor usa otros certificados
    └── datos/
        ├── ROOT-PASSWORD.txt    ← si dejaste que el script la generara
        ├── INSTALACION-DATOS.md ← lo que generó el servidor (Mi PC → Traer datos)
        └── proxmox_token        ← token de Terraform (solo independientes; opcional si
                                   lo tienes en tu gestor de contraseñas)
```

## Certificados

Tienen que cubrir el enrollment y el panel de Defguard de cada servidor
independiente (un wildcard `*.tudominio.com` vale). Si no los pones, nginx arranca
con uno **autofirmado temporal** y luego los cambias con
`ansible-playbook playbooks/update-certs.yml`. Los nodos de un cluster no los usan.

## Cuidado

- Una ISO con certificados lleva tu clave privada dentro: guarda el USB como una
  contraseña.
- Pasa las contraseñas a tu gestor y borra los `.txt` / `.md` cuando puedas.
