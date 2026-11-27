# Nexora v10

Cuatro apps + un solo SQL. Cada app se publica por separado (su propio proyecto/dominio en Vercel).

| Carpeta | App |
|---|---|
| `SQL/nexora.sql` | TODO el backend. Se pega completo en Supabase > SQL Editor > Run (se puede repetir sin problema) |
| `SQL/verificacion.sql` | Solo lee. Comprueba que seguridad y cuentas estén bien (todo debe decir OK) |
| `App1/` | Nexora (clientes) |
| `App2/` | Nexora Business (negocios) |
| `App3/` | Nexora Driver (repartidores) |
| `App4/` | Nexora Admin (panel web) |
| `PRUEBAS.md` | Lista de pruebas antes del lanzamiento |

## Puesta en marcha
1. Supabase > Authentication > Providers > Email: desactiva **Confirm email**.
2. Supabase > Authentication > URL Configuration: agrega la dirección de cada app en *Redirect URLs* (para recuperar contraseña).
3. Pega y ejecuta `SQL/nexora.sql` completo.
4. En `config.js` de las 4 apps pon `SUPABASE_URL` y `SUPABASE_ANON_KEY` (clave **anon**, nunca la `service_role`).
5. Regístrate con `ortunoivan2000@gmail.com` en cualquier app y vuelve a pegar el SQL: quedas como administrador.
6. Ejecuta `SQL/verificacion.sql`: todo en OK.
7. Sube cada carpeta AppX a su propio proyecto de Vercel (ya traen `vercel.json`).

## Qué cambió en v10
**Arreglo**: los clientes no veían productos ni precios al entrar a una tienda. Ahora el SQL da permiso a la función de precios (customer_price) y App1 muestra mensajes claros en vez de pantalla vacía. Hay una prueba nueva en verificacion.sql.

## Qué cambió en v9
**Seguridad**: sin modo demo, sin cuentas ni contraseñas de prueba (el SQL borra las que existan), sin aprobaciones automáticas de repartidores ni depósitos; funciones SQL cerradas (solo se pueden llamar las necesarias, nada para visitantes anónimos); documentos INE/rostro en bucket privado y no se pueden cambiar tras la aprobación; límites de tamaño/tipo de fotos; candado para que pedidos cancelados/entregados no se reactiven; el admin no puede bloquear ni borrar a otro admin.

**Finanzas**: libro contable automático (`ledger`) que no se puede editar ni borrar (se corrige con ajustes); cada movimiento tiene clave única para que no se duplique; historial de cambios financieros y de acciones del admin (`audit_log`); los depósitos pendientes **ya no bajan** la deuda, solo los confirmados; un depósito ya decidido no se puede cambiar; no se puede depositar más de lo que se debe.

**Repartidores**: para aprobar se verifican INE y rostro; para aceptar un pedido debe estar en línea, con ubicación reciente, dentro del radio, sin bloqueo y bajo el límite de pedidos activos; historial de entregas completo.

**Empleados**: contratación con historial, asistencia, sueldos, anticipos, descuentos, bonos y pagos de nómina; ganancias de empleado (de NEXORA) separadas de las del independiente; el historial se conserva al terminar la contratación.

**Pedidos**: precios, disponibilidad, negocio activo, cantidades y envío validados en el servidor; anti-duplicado; límite de pedidos abiertos; el cliente puede cancelar antes de la recogida; incidencias registradas (automáticas y reportadas).

**Negocios y clientes**: registro libre sin aprobación (el admin solo puede suspender); biblioteca de imágenes administrada desde el panel (App4 > Biblioteca de imágenes).

**Panel admin (App4)**: nuevas secciones *Contabilidad*, *Empleados y nómina*, *Historial e incidencias* y *Biblioteca de imágenes*.

**Publicación**: service workers y manifests actualizados, `vercel.json` con cabeceras de seguridad, franja roja cuando no hay Internet.

## Notas
- Las cuentas viejas con correo `telefono@nexora.app` siguen entrando escribiendo ese correo, pero no reciben correos de recuperación.
- Los IDs (0001…) los genera el sistema y nunca se editan.
- Soporte: tabla `settings`, fila `support_phone`, con lada (ej. 522311234567).
- Formas de depósito: `settings.pay_methods`, ej. `[{"type":"transfer","label":"Transferencia","detail":"CLABE 0123..."}]`.
- Envío: `settings.delivery_mode` = `per_km` | `tiered` | `reference` (se configura en App4 > Ajustes).
