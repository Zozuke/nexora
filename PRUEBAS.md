# Nexora v9 · Guía de pruebas antes del lanzamiento

Marca cada una cuando la pruebes **con cuentas reales** (no hay cuentas de prueba en v9).
Prepara: 1 cliente, 1 negocio, 2 repartidores, 1 admin, y un teléfono Android y uno iPhone.

## A. Registro y acceso
- [ ] Cliente se registra con correo + teléfono y entra **sin aprobación** de nadie.
- [ ] Negocio se registra, crea su tienda y sus productos y **ya aparece a los clientes** sin aprobación.
- [ ] Repartidor se registra, sube INE y selfie, queda **"En revisión"** y no puede aceptar pedidos.
- [ ] Admin intenta aprobar a un repartidor **sin documentos** → debe salir error. Con documentos → se aprueba.
- [ ] "¿Olvidaste tu contraseña?" llega al correo (App1, App2, App3).

## B. Pedidos completos
- [ ] Cliente hace un pedido de 2 negocios. El precio y el envío salen del servidor.
- [ ] Doble toque en "Pedir" → NO se crean dos pedidos.
- [ ] Un producto pausado por el negocio ya no se puede pedir (sale aviso).
- [ ] Repartidor **desconectado** intenta aceptar → "Primero conéctate".
- [ ] Repartidor muy lejos (más de `driver_radius_km`) intenta aceptar → "queda muy lejos".
- [ ] Repartidor con 2 pedidos activos intenta un tercero → "máximo de entregas".
- [ ] Recoge en cada tienda, entrega, y el pedido pasa a Entregado. Aparece en Contabilidad.
- [ ] Cliente cancela antes de que recojan → OK. Cancela después de recoger → "ya en camino".
- [ ] Un pedido cancelado **no se puede reactivar** (ni desde el panel).

## C. Dinero
- [ ] Repartidor independiente: lo que debe = tarjetas + extra por producto + % de NEXORA.
- [ ] Repartidor manda depósito → **su deuda NO baja** hasta que el admin lo confirma.
- [ ] Admin confirma → la deuda baja y aparece en Contabilidad. Confirmar otra vez → error.
- [ ] Deuda sobre el límite → repartidor bloqueado para aceptar.
- [ ] Pago a negocio con tarjeta (si la activas) → "Marcar pagado" una sola vez.
- [ ] En Contabilidad intenta editar/borrar un movimiento desde SQL → debe rechazarlo.
- [ ] Corre `SQL/verificacion.sql`: todo en OK y el "Cuadre de pedidos entregados" en OK.

## D. Empleados
- [ ] Contrata a un repartidor aprobado con sueldo diario.
- [ ] Marca asistencia de hoy, un anticipo, un descuento y un pago de sueldo (Empleados y nómina).
- [ ] Un pago mayor al saldo debe rechazarse.
- [ ] Sus entregas salen como "ganancia de empleado" (es de NEXORA) y él debe depositar todo lo cobrado.
- [ ] Termina su contratación → su historial y saldos se conservan.

## E. Seguridad (con cuentas distintas)
- [ ] Un cliente no puede ver pedidos de otro cliente.
- [ ] Un negocio no puede editar productos de otro negocio.
- [ ] Un repartidor no puede ver teléfono del cliente antes de aceptar.
- [ ] Un usuario no puede cambiarse el rol a admin (probar desde la consola del navegador).
- [ ] Las fotos de INE/rostro solo las ve su dueño y el admin.
- [ ] Un admin no puede bloquear/borrar a otro admin.

## F. Conexión y teléfonos
- [ ] Apaga Internet con la app abierta → aparece la franja roja "Sin conexión" y al volver desaparece.
- [ ] Las 4 apps se instalan (Agregar a pantalla de inicio) y abren en el teléfono.
- [ ] Notificaciones/tiempo real: un pedido nuevo aparece al negocio y al admin sin recargar.

## G. Prueba piloto en Cuautempan
- [ ] 1 semana con pocos negocios y 2–3 repartidores reales. Revisa cada día Contabilidad e Historial e incidencias.
