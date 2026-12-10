# Carpeta privada

Todo lo que hay aquí está en `.gitignore`: **nada se sube a git** (salvo este
README). Es donde van los archivos sensibles y las descargas.

```
privado/
├── certs/
│   ├── fullchain.pem        ← cópialo tú (certificado + cadena)
│   └── privkey.pem          ← cópialo tú (clave privada, ¡secreta!)
├── iso/
│   ├── proxmox-ve_*.iso     ← ISO oficial (la descarga el script)
│   └── proxmox-auto-*.iso← tu ISO automática (la crea el script)
└── datos/
    ├── ROOT-PASSWORD.txt    ← si dejaste que el script la generara
    ├── INSTALACION-DATOS.md     ← lo que el servidor generó (opción 4)
    └── proxmox_token        ← token de Terraform (opción 4)
```

## Certificados

Tienen que cubrir `@@ENROLL_DOMAIN@@` y `@@PANEL_DOMAIN@@`
(un wildcard `*.@@DOMAIN@@` vale). Si no los pones, nginx arranca con uno
**autofirmado temporal** y luego los cambias con
`ansible-playbook playbooks/update-certs.yml`.

## Cuidado

- La ISO generada lleva tu clave privada dentro: guarda el USB como una
  contraseña.
- Pasa las contraseñas a tu gestor y borra los `.txt` / `.md` cuando puedas.
