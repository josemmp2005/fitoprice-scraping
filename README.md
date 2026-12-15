# FitoPrice Scraping (n8n)

Este repositorio contiene los **workflows de n8n** de FitoPrice:

- `scraper_fitoprice.json`: recoge cada mes los precios de fitosanitarios, fertilizantes y abonos
  de las tiendas online registradas en el panel de administración.
- `registro_oficial.json`: carga cada semana el Registro Oficial de Productos Fitosanitarios del
  Ministerio de Agricultura (usos autorizados, dosis y plazos de seguridad).

En producción n8n no está encendido todo el tiempo: **GitHub Actions** lo arranca a su hora,
ejecuta el workflow contra la API desplegada en Vercel y lo apaga (ver [En producción](#en-producción-github-actions)).
En local corre en Docker junto a la base de datos.

---

## Precios de las tiendas

El workflow `workflows/scraper_fitoprice.json` lee los precios **el día 1 de cada mes**.
También se puede lanzar a mano.

1. **Páginas activas:** pide a la API (`GET /scraping/jobs`) las páginas activas de cada tienda y sus selectores CSS.
2. **Descargar catálogo:** descarga cada página y sigue la paginación (enlace `rel="next"`, hasta 20 páginas),
   con 1,5 s de pausa entre peticiones para no cargar las webs.
3. **Separar fichas:** parte el listado en una ficha por producto, con el selector de ficha.
4. **Leer ficha:** busca dentro de cada ficha el nombre, el precio, la imagen y el enlace.
   Así cada precio queda siempre con su producto, aunque a alguno le falte el precio.
5. **Preparar envío:** pasa los precios a céntimos ("1.250,50 €" → 125050). Si hay oferta, coge el precio rebajado.
   También completa las URLs y quita los productos repetidos en varias categorías.
   Si el precio es por unidad ("22,00 € por litro", como en FertiTienda), lo marca en `price_unit` ("L" o "kg")
   y la API lo pasa a precio del envase con el tamaño que pone el nombre.
6. **Guardar precios:** envía todo a la API (`POST /products/import`), que guarda una lectura de precio por producto
   y, si el producto es nuevo, copia su foto a Cloudflare R2.
   Si no se ha leído ningún producto, el workflow termina con error: probablemente una tienda ha cambiado su HTML.
7. **Avisar de páginas sin leer:** revisa las páginas que no tenían productos. Los precios de las demás ya están guardados.
   - Si la tienda **bloquea la descarga** (403, 429, 5xx, página de Cloudflare o sin respuesta), la ejecución termina
     bien, con un aviso en amarillo que dice qué tienda es ("FertiTienda (HTTP 403): 6 páginas"). Esa tienda se queda
     con sus últimos precios. Agricoal y FertiTienda bloquean las descargas desde GitHub Actions.
   - Si la página **se descarga pero no tiene productos** (o da 404), termina con error: la tienda ha cambiado su web
     y hay que revisar la URL o los selectores en Admin > Scraping.
   - Si **no se ha podido descargar ninguna página**, también termina con error, porque no se ha guardado nada.

n8n no se conecta a la base de datos: solo habla con la API de FitoPrice,
con la cabecera `X-API-Key` (la variable `SCRAPER_API_KEY` del backend).

Las páginas y los selectores se editan en el panel de FitoPrice (Admin > Scraping), no en el workflow.

---

## Registro oficial de fitosanitarios

El workflow `workflows/registro_oficial.json` se ejecuta **cada sábado**.
El Ministerio actualiza el registro los viernes desde las 14:00.

1. **Descargar registro:** pide a `servicio.mapa.gob.es/regfiweb` el "Listado completo de Productos Autorizados
   para el Cuaderno de Explotaciones Agrarias" (~90 MB de JSON, unos 2.100 productos).
   No es una API documentada: es la misma petición que hace el botón de la web (Resúmenes).
   Si el Ministerio cambia su web, este paso fallará y habrá que revisarlo.
2. **Preparar lotes:** decodifica el fichero, que viene como JSON dentro de texto varias veces. Se queda con
   nombres, titular, composición y usos (cultivo, plaga, dosis, plazo de seguridad) y lo parte en lotes de 100
   (menos de 2 MB cada uno, por debajo del límite de 4,5 MB de Vercel).
3. **Guardar en FitoPrice:** envía los lotes a `POST /registry/import` de uno en uno (nodo *Lote a lote*), con hasta
   3 intentos. Con el último, la API borra los productos que ya no están autorizados y enlaza el registro con los
   productos de las tiendas. Por eso no se pueden enviar a la vez: el borrado se cruzaría con lotes a medio guardar.

Este workflow no guarda en el historial de n8n las ejecuciones correctas, para no llenar su base de datos
con 90 MB cada semana. Las que fallan sí se guardan.

---

## En producción (GitHub Actions)

`.github/workflows/n8n.yml` construye la imagen del `Dockerfile`, ejecuta **un** workflow y se apaga.
Así no hace falta un servidor con n8n encendido (los planes gratuitos se duermen y no saltan los horarios).

| Cuándo (UTC) | Hora en Madrid | Workflow |
|---|---|---|
| El día 1 de cada mes a las 5:17 | 6:17 en invierno, 7:17 en verano | `FitoPriceScraper` (precios) |
| Sábados a las 5:17 | ídem | `FitoPriceRegOfic` (registro oficial) |

Si el día 1 cae en sábado, se lanzan las dos ejecuciones por separado.

**Configuración (una vez):** en GitHub, *Settings > Secrets and variables > Actions > New repository secret*:

| Secreto | Valor |
|---|---|
| `FITOPRICE_API_URL` | URL de la API en Vercel, sin barra final (p. ej. `https://fitoprice-backend.vercel.app`) |
| `FITOPRICE_API_KEY` | el `SCRAPER_API_KEY` configurado en Vercel |

**Lanzarlo a mano:** pestaña *Actions > n8n > Run workflow* y elige el workflow.

A tener en cuenta:
- GitHub solo lanza los horarios desde la **rama por defecto** (`main`): los cambios de `develop` no cuentan hasta fusionarlos.
- GitHub puede retrasar los horarios varias horas, y desactiva los programados si el repositorio pasa 60 días sin actividad
  (se reactivan desde la pestaña *Actions*).
- Si un workflow falla, la ejecución sale en rojo con el final de la salida de n8n y GitHub avisa por correo.

**Cómo se ejecuta:** `run.sh` importa los workflows y lanza el de la variable `WORKFLOW` con `n8n execute`.
La salida completa de n8n (megas, con el registro) se guarda en un archivo y solo se muestra si falla.
También se puede usar fuera de Actions:

```bash
docker build -t fitoprice-n8n .
docker run --rm -e FITOPRICE_API_URL=https://tu-api -e FITOPRICE_API_KEY=... fitoprice-n8n
docker run --rm -e WORKFLOW=FitoPriceRegOfic -e FITOPRICE_API_URL=https://tu-api -e FITOPRICE_API_KEY=... fitoprice-n8n
```

---

## Arranque en local

n8n se levanta con el `docker-compose.yml` del backend, junto a PostgreSQL:

```bash
cd ../FitoPrice-backend
docker compose up -d          # n8n en http://localhost:5678
```

El contenedor recibe dos variables, que los workflows leen con `$env`:

| Variable | Valor en local |
|---|---|
| `FITOPRICE_API_URL` | `http://host.docker.internal:3000` (la API corriendo en tu equipo) |
| `FITOPRICE_API_KEY` | `SCRAPER_API_KEY` del `.env` del backend |

En local los horarios son los del propio n8n (precios el día 1 de cada mes a las 7:00 y registro los sábados a las 6:00, hora de Madrid)
y escriben en la base de datos local, no en la de producción.

La primera vez hay que importar y publicar los workflows (así quedan activos sus horarios):

```bash
docker exec fitoprice-n8n n8n import:workflow --separate --input=/workflows
docker exec fitoprice-n8n n8n publish:workflow --id=FitoPriceScraper
docker exec fitoprice-n8n n8n publish:workflow --id=FitoPriceRegOfic
docker restart fitoprice-n8n
```

Al abrir http://localhost:5678 por primera vez, n8n pide crear la cuenta de propietario.

Para lanzar una lectura en cualquier momento: abre el workflow en n8n y pulsa *Execute workflow*.

> Si cambias un workflow en el editor de n8n, expórtalo a `workflows/` para guardarlo en el repositorio
> (GitHub Actions usa los archivos del repositorio, no lo que haya en tu n8n local).
> Volver a importar los archivos sobrescribe la versión de n8n y la desactiva: publícala otra vez y reinicia el contenedor.

---

## Tecnologías

- **n8n 3.2**: Schedule Trigger, HTTP Request (con paginación), HTML, Split Out y Code.
- **Docker**: en local n8n corre en un contenedor junto a la base de datos; en producción, una imagen de un solo uso.
- **GitHub Actions**: programa las ejecuciones en producción.
- **API de FitoPrice** (Express + PostgreSQL): origen de la configuración y destino de los precios y del registro.
