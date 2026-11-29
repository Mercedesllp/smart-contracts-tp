#set page(
  paper: "a4",
  margin: (x: 2.2cm, y: 2.2cm),
  numbering: "1",
  number-align: center,
)
#set text(lang: "es", size: 10.5pt)
#set par(justify: true, leading: 0.65em)
#set list(indent: 0.5em, body-indent: 0.6em)
#import "@preview/splash:0.5.0": tol-muted
#set page(paper: "a4", margin: (x: 2cm, y: 2cm), numbering: "1")
#set text(lang: "es", size: 10pt)
#set par(justify: true, leading: 0.6em)
#set heading(numbering: "1.")
#show heading.where(level: 1): set block(above: 1.2em, below: 0.7em)
#show raw.where(block: true): block.with(fill: luma(245), inset: 7pt, radius: 3pt, width: 100%)
#show table.cell.where(y: 0): strong

#show raw: set text(weight: "bold", fill: tol-muted.green )

#align(center)[
  #text(size: 16pt, weight: "bold")[Trabajo final de Smart]

  #text(size: 12pt)[Smart Contracts · Tercer bimestre 2026]

  Victoria Belén Arce · Mercedes Llanos Pontaut
]

#v(0.8em)

#grid(
  columns: (auto, 1fr),
  column-gutter: 1em,
  row-gutter: 0.7em,
  [*Vulnerabilidades asignadas:*],
  [E4 · Aleatoriedad on-chain y manipulación de precio (Ethereum) — C2 · Other redeemer (Cardano)],
  [*Código:*],
  [`ethereum/src/Sorteo.sol`, `ethereum/test/Sorteo.t.sol` (corre con `forge test`) · `cardano/validators/fondo.ak` (corre con `aiken check`)],
)

#v(0.4em)

= Parte 1 — Aleatoriedad on-chain y manipulación de precio

== Qué es

Un contrato que necesita \"azar\" (por ejemplo, un sorteo) no puede tirar un dado: toda la información que lee de la blockchain es pública y, en parte, la puede influenciar alguien. Si el resultado se calcula con esos datos, cualquiera puede saberlo de antemano o empujarlo a su favor. Lo mismo ocurre con los precios, si un contrato se fija cuánto vale algo mirando un exchange descentralizado, un atacante con mucho capital puede inflar ese precio por un instante y aprovecharse mientras el contrato lo cree.

== Por qué existe en Ethereum

La EVM es determinista: todos los nodos tienen que llegar exactamente al mismo resultado, así que adentro de la ejecución no puede haber nada realmente aleatorio. Lo que la gente usa en su lugar (`block.timestamp`, `blockhash`, `block.prevrandao`) no sirve: o ya se conoce antes de ejecutar la transacción, o lo elige quien propone el bloque.

Además está la atomicidad: en una sola transacción se puede mover el estado de otro contrato (por ejemplo, las reservas de un pool), leerlo y después deshacer el cambio. Y si al final el resultado no conviene, se revierte todo como si nada hubiera pasado. Es decir, probar es gratis, solo se pierde el gas.

== Un ejemplo mínimo que la exhibe. 

Hicimos un sorteo que usa un pool como fuente de azar.

`SorteoVulnerable` vende tickets de 1 ETH. Cuando alguien llama a `sortear()`, el ganador sale de un hash de las reservas de un pool AMM (`Pool`, de producto constante) y se lleva todo el pozo:

```solidity
uint256 semilla = uint256(keccak256(abi.encodePacked(pool.reservaEth(), pool.reservaTkn())));
ganador = jugadores[semilla % jugadores.length];
```

Mezclamos los dos casos del capítulo 9 de _Mastering Ethereum_: como en *Fomo3D*, la \"aleatoriedad\" sale de datos on-chain que un contrato atacante recalcula en la misma transacción; como en *Mango Markets*, ese dato es el estado de un mercado que se manipula con un swap. Por el hash, no hace falta mucho capital: cualquier movimiento del pool, aunque sea de 0,01 ETH, cambia al ganador.

== Un test que la demuestra

Iniciamos con 10 jugadores honestos y el atacante comprando un ticket. El contrato `Atacante` hace todo en una transacción: compra TKN en el pool (mueve las reservas), llama a `sortear()`, vende los TKN (deshace el swap) y, si no ganó, revierte con `NoGane()`. El test prueba montos de 0,01, 0,02, 0,03 ETH, etc.,  hasta que uno no revierte.

- `testFuzz_Vulnerable_ElGanadorSePuedePredecir`: Para cualquier estado del pool, el ganador calculado afuera coincide con el real.

- `test_Vulnerable_AtacanteGanaElPozo`: El atacante se lleva el pozo (≈ +10 ETH), el sorteo queda en 0 y la reserva del pool queda prácticamente igual (la manipulación no deja rastro).

Salida de `forge test --match-contract SorteoVulnerableTest -vv`:
``` 
[PASS] testFuzz_Vulnerable_ElGanadorSePuedePredecir(uint256) (runs: 256, μ: 1008839, ~: 1010535)
[PASS] test_ComprarTicket_EmiteEvento() (gas: 67913)
[PASS] test_ComprarTicket_RevierteConMontoIncorrecto() (gas: 18634)
[PASS] test_Vulnerable_AtacanteGanaElPozo() (gas: 2026079)
Logs:
  intentos hasta ganar: 10
  ETH final del atacante: 19.999999999999999999
```

== El fix

`SorteoFixed` le pide el número a un VRF (aleatoriedad verificable, como Chainlink VRF). `sortear()` solo *pide* el número, y el ganador recién se define cuando el VRF responde llamando a `recibirAleatoriedad()` en otra transacción. Además, solo el VRF puede responder (`soloVRF`), el número no se puede volver a pedir y en cuanto se pide se cierra la venta de tickets.

Con el fix, *el mismo ataque deja de funcionar*: \
`test_Fixed_AtacanteNoGana` muestra que ninguno de los 500 intentos gana. En la transacción donde se pide el número todavía no hay ganador, así que el \"revierto si no gané\" no tiene nada que mirar. Y `testFuzz_Fixed_ElPoolNoInfluye` muestra que mover el pool no cambia quién gana.

*Qué cuesta el fix:* ya no se puede resolver el sorteo en la misma transacción (por ejemplo, un juego de "tirá el dado y cobrá al toque"), hay que esperar unos bloques. También agrega una dependencia: si el VRF no responde, el pozo queda trabado (un fix más completo pondría un plazo con reembolso). Y sale más caro: la tarifa del VRF, el gas del callback y dos variables más en storage. La alternativa sin terceros, commit-reveal, tiene su propio problema: el último en revelar puede no hacerlo si ve que pierde.

_Ojo, es una simplificación:_ el VRF es una interfaz nuestra y en los tests lo reemplaza un mock. En producción, la seguridad la da la prueba criptográfica de Chainlink, que el mock no reproduce.

Salida de `forge test --match-contract SorteoFixedTest -vv`:
```
[PASS] testFuzz_Fixed_ElPoolNoInfluye(uint256,uint256) (runs: 256, μ: 1059014, ~: 1061935)
[PASS] test_Fixed_AtacanteNoGana() (gas: 64707809)
[PASS] test_Fixed_AtacarRevierte() (gas: 1006483)
[PASS] test_Fixed_NoSePuedeVolverAPedir() (gas: 973108)
[PASS] test_Fixed_NoSeVendenTicketsDespuesDeSortear() (gas: 983363)
[PASS] test_Fixed_SoloElVRFPuedeResponder() (gas: 974459)
```

== ¿Alguna herramienta lo detecta?

Corrimos `slither src/Sorteo.sol`, que analiza los 4 contratos del archivo con 102 detectores y obtuvimos:

```
INFO:Detectors:
Detector: reentrancy-events
Reentrancy in SorteoFixed.sortear() (src/Sorteo.sol#153-160):
  External calls:
  - requestId = vrf.pedirAleatoriedad() (src/Sorteo.sol#158)
  Event emitted after the call(s):
  - AleatoriedadPedida(requestId) (src/Sorteo.sol#159)
Reference: https://github.com/crytic/slither/wiki/Detector-Documentation#reentrancy-vulnerabilities-4
INFO:Detectors:
Detector: low-level-calls
Low level call in Pool.vender(uint256) (src/Sorteo.sol#39-46):
  - (ok,None) = msg.sender.call{value: salida}() (src/Sorteo.sol#44)
Low level call in SorteoVulnerable.sortear() (src/Sorteo.sol#83-96):
  - (ok,None) = ganador.call{value: premio}() (src/Sorteo.sol#94)
Low level call in SorteoFixed.recibirAleatoriedad(uint256,uint256) (src/Sorteo.sol#163-172):
  - (ok,None) = ganador.call{value: premio}() (src/Sorteo.sol#170)
Reference: https://github.com/crytic/slither/wiki/Detector-Documentation#low-level-calls
INFO:Slither:src/Sorteo.sol analyzed (4 contracts with 102 detectors), 4 result(s) found
```

- *Fuente de aleatoriedad.* No saltó `weak-prng`. Ese detector busca un módulo sobre `block.timestamp` o `blockhash`, y en nuestro caso la semilla sale de otro contrato (`pool.reservaEth()`), así que no la ve. Es un patrón sintáctico: Slither no sabe de dónde viene el dato ni quién lo puede mover.
- *Oráculo.* Ninguno de los 102 detectores marcó que se use el estado de un pool como fuente de verdad. Que ese estado sea manipulable es una propiedad *económica*, y no se ve en el código.
- *Ruido.* Salieron 4 avisos y ninguno tiene que ver con el bug. Tres son `low-level-calls`, por los `call` que mandan ETH (`Pool.vender`, `SorteoVulnerable.sortear` y `SorteoFixed.recibirAleatoriedad`). El cuarto es `reentrancy-events` en `SorteoFixed.sortear()`: avisa que se emite un evento después de llamar al VRF, pero el VRF es una dirección fija (`immutable`) y no hay estado que se pueda pisar. 
- *Antes y después del fix.* Los dos contratos están en el mismo archivo, así que una sola corrida cubre ambos. En `SorteoVulnerable` solo aparece el `low-level-calls` y el bug real pasa de largo. En `SorteoFixed` queda el mismo `low-level-calls` y aparece uno nuevo (`reentrancy-events`) *por culpa del fix*, que agrega una llamada externa al VRF. La herramienta no notó que arreglamos el bug, y lo único que ve de distinto es una advertencia nueva e inofensiva.

*En resumen: no la detecta, y encima opina de otra cosa.*

== ¿Tiene un análogo en Cardano?

*Aleatoriedad.* Sí tiene análogo, y en cierto modo es peor. En Cardano un validator de Aiken ni siquiera tiene de dónde sacar azar: solo ve la transacción que lo gasta (inputs, outputs, firmantes, redeemer y el rango de validez), y no hay hash de bloque ni timestamp exacto. El problema es que todo eso lo elige quien arma la transacción, así que si el validator saca un \"azar\" de ahí, el atacante simplemente arma la transacción con los valores que lo hacen ganar. Y como puede simularla antes de mandarla, sabe el resultado de antemano y solo envía la que le sirve. La solución es la misma que en Ethereum: un oráculo que firme el número, o commit-reveal.

*Manipulación de precio.* También tiene análogo, pero con otra forma. Un validator puede leer el UTxO de un pool de un DEX como `reference input` y confiar en ese precio, igual que en Ethereum. La diferencia es que acá no se puede mover el pool, leer el precio y deshacerlo todo dentro de una sola transacción, porque una transacción solo puede leer UTxOs que ya existían antes de ella. Para manipular el precio hacen falta varias transacciones (mover, usar el precio inflado, deshacer), que es más trabajoso y más riesgoso, aunque no imposible. Y aparece un problema propio de Cardano: si el validator no verifica que ese UTxO es el verdadero (por ejemplo, con un NFT que solo el protocolo puede emitir), el atacante no necesita mover el mercado, directamente crea un UTxO falso con el precio que quiera (C1).

= Parte 2 — Other redeemer

== Qué es

En Cardano, cuando se gasta un UTxO de un contrato, quien arma la transacción elige qué operación quiere hacer: eso es el redeemer. Es como un menú de opciones. Un fondo, por ejemplo, puede tener `Depositar`, `Retirar` y `Donar`, y cada una tiene sus propias reglas, unas más estrictas y otras más flojas. El problema aparece cuando un script da por hecho que el otro se está usando con la opción estricta (o sea que se emitan o se quemen exactamente las cuotas que corresponden), sin comprobarlo. El atacante elige la opción floja y se saltea los controles.

== Por qué existe en EUTXO 

En EUTXO los contratos no se llaman entre sí: en una misma transacción cada script corre por su cuenta y lo único que ve es la transacción. Entonces, para coordinar dos scripts, lo normal es que uno se limite a chequear que el otro "esté presente" (por ejemplo, que se esté gastando el UTxO que tiene cierto NFT) y le deje a ese otro el resto de los controles. El problema es que el redeemer de cada input lo elige quien arma la transacción, no el script que delega. Si no mira en `tx.redeemers` con cuál se está usando el otro, está confiando en algo que controla el atacante.

== Un ejemplo mínimo que la exhibe.

Hicimos un fondo común que emite cuotas de ejemplo.

`fondo.ak` modela un fondo común de inversión: se deposita ADA y se reciben *cuotas* (un token nativo) que representan la parte de cada uno; después se queman cuotas y se retira la parte proporcional.

- `fondo_comun` (spend) guarda en su datum `Fondo { total_cuotas }` las cuotas en circulación, un estado que cambia en cada transacción. Tiene tres redeemers: `Depositar { monto }` y `Retirar { cuotas }` (caminos fuertes: controlan que se emitan o quemen exactamente las cuotas que corresponden) y `Donar` (camino débil: cualquiera suma ADA al fondo; no mira el mint, porque \"donar no emite cuotas\").
- `emision_cuotas_vulnerable` (mint) es la política de las cuotas. No cuenta nada por su cuenta: exige que se gaste el NFT del fondo y asume que el fondo corre con `Depositar` o `Retirar`.

Cada opción, por separado, está bien: `Donar` no necesita mirar el mint. El bug está en la suposición entre los dos scripts: la política de emisión da por hecho que el fondo ya controló la emisión, y el fondo, al ser una donación, no la controla. Cada uno confía en que el otro hace el control y al final no lo hace nadie.

== El test que la demuestra

El test arma la transacción del atacante y afirma que los scripts la aprueban. *El test pasa, y ese pase es el bug.*

- *Tx 1:* El atacante gasta el fondo con `Donar` (1 ADA) y en la misma transacción emite un billón de cuotas. `poc_tx1_el_fondo_aprueba_la_donacion` y `poc_tx1_la_politica_vulnerable_aprueba_la_emision` muestran que los dos scripts la aprueban. El datum no cambia: el fondo no se entera de esas cuotas.
- *Tx 2:* Por el camino fuerte (`Retirar`), quema mil millones de cuotas, que es lo que el fondo cree que hay en circulación, y se lleva todo: `poc_tx2_vacia_el_fondo`. Puso 1 ADA y se llevó los 1.000 ADA de los demás.
- *El fuerte lo prohíbe:* `fondo_depositar_con_emision_inflada_falla` muestra que intentar lo mismo con `Depositar` es rechazado.


Salida de `aiken check`:

```
    ┍━ fondo ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
    │ PASS [mem: 154.06 K, cpu:  46.73 M] fondo_depositar_legitimo_pasa
    │ PASS [mem: 155.79 K, cpu:  47.38 M] fondo_retirar_legitimo_pasa
    │ PASS [mem: 129.21 K, cpu:  39.63 M] fondo_donar_legitimo_pasa
    │ PASS [mem: 154.76 K, cpu:  46.92 M] fondo_depositar_con_emision_inflada_falla
    │ PASS [mem:  92.58 K, cpu:  25.40 M] vuln_mint_deposito_legitimo_pasa
    │ PASS [mem: 132.47 K, cpu:  40.39 M] poc_tx1_el_fondo_aprueba_la_donacion
    │ PASS [mem:  92.58 K, cpu:  25.40 M] poc_tx1_la_politica_vulnerable_aprueba_la_emision
    │ PASS [mem: 168.35 K, cpu:  51.16 M] poc_tx2_vacia_el_fondo
    │ PASS [mem: 118.30 K, cpu:  35.41 M] fix_tx1_la_politica_rechaza_emitir_con_donar
    │ PASS [mem: 118.15 K, cpu:  35.31 M] fix_mint_deposito_legitimo_pasa
    │ PASS [mem: 119.96 K, cpu:  35.86 M] fix_quema_retiro_legitimo_pasa
    │ PASS [mem: 117.90 K, cpu:  34.11 M] fix_sin_redeemer_del_fondo_falla
    │ PASS [mem:  77.33 K, cpu:  20.80 M] fix_sin_el_fondo_falla
    │ PASS [after   1 test] prop_vuln_solo_depositar_o_retirar_habilitan_el_mint
    │ ★ counterexample
    │ │ Donar
    │ PASS [after 100 tests] prop_fix_solo_depositar_o_retirar_habilitan_el_mint
    ┕━━━━━━━━━━━━━━━━━━━━━━━━━━━━━ with --seed=1348239885 → 15 tests | 15 passed | 0 failed
```

== El fix

`emision_cuotas` busca el input que tiene el NFT del fondo, mira en `tx.redeemers` con qué opción se está gastando y exige de forma explícita que sea `Depositar` o `Retirar`. En vez de asumir, enumera lo que acepta y todo lo demás se rechaza.

Apuntado al fix, el PoC da vuelta: `fix_tx1_la_politica_rechaza_emitir_con_donar`. Los usos legítimos siguen andando (`fix_mint_deposito_legitimo_pasa`, `fix_quema_retiro_legitimo_pasa`). Este último importa: la política también corre al quemar, así que un fix que solo aceptara `Depositar` rompería los retiros.

*Qué cuesta el fix:* ya no se puede donar y emitir o quemar cuotas en la misma transacción (por ejemplo, un depósito con propina): hay que hacer dos. Además, los dos scripts quedan atados, porque comparten el tipo `RedeemerFondo`: si le agregás una opción nueva al fondo, tenés que decidir también si la política la acepta o no. Y sale más caro, porque ahora la política tiene que recorrer `tx.redeemers` y convertir el `Data` a `RedeemerFondo`.

*Costo en ExUnits* (misma transacción, salida de `aiken check`):

#align(center)[
  #table(
    columns: (1fr, 3.2cm, 3.2cm),
    align: (left, center, center),
    stroke: 0.5pt + luma(150),
    inset: 6pt,
    table.header([*Test*], [*mem*], [*cpu*]),
    [`vuln_mint_deposito_legitimo_pasa`], [`92.58 K`], [`25.40 M`],
    [`fix_mint_deposito_legitimo_pasa`], [`118.15 K`], [`35.31 M`],
  )
]

== ¿Alguna herramienta lo detecta?

Para esto usamos un property test, como pide la consigna: un generador prueba todas las opciones de `RedeemerFondo` (`Depositar` y `Retirar` con montos al azar, y `Donar`), arma la transacción del ataque con cada una y verifica que la política apruebe solo si la opción controla el mint.

- `prop_vuln_solo_depositar_o_retirar_habilitan_el_mint`, contra la versión vulnerable: *la propiedad falla* y `aiken check` muestra el contraejemplo `Donar`. Está marcado como `fail`, así que el test "pasa" cuando encuentra el contraejemplo, y de esa forma la carpeta pasa `aiken check`.
- `prop_fix_solo_depositar_o_retirar_habilitan_el_mint`, contra el fix: pasa en los 100 casos.

```
    │ PASS [after   1 test] prop_vuln_solo_depositar_o_retirar_habilitan_el_mint
    │ ★ counterexample
    │ │ Donar
    │ PASS [after 100 tests] prop_fix_solo_depositar_o_retirar_habilitan_el_mint
```

La herramienta sí la detecta, pero solo porque nosotros escribimos la propiedad correcta. El property test no te dice qué tenés que preguntar: la suposición "el fondo corre con `Depositar` o `Retirar`" es una intención del diseño que no está escrita en ningún lado del código, y para formularla hay que conocer la vulnerabilidad de antemano.

== ¿Tiene un análogo en Ethereum?

*No en su forma directa.* En la EVM un contrato que delega un control en otro lo llama, y al llamarlo elige qué función ejecuta: el \"redeemer\" lo fija el que delega, no un tercero. No existe \"el otro contrato se ejecutó, pero no sé con qué función\", porque la ejecución es secuencial y la llamada es explícita.

*Sí en una forma equivalente: confiar en quién llama y no en por qué.* El análogo es el control de acceso por identidad, `require(msg.sender == vault)`, cuando el contrato confiado tiene un camino débil que un atacante puede disparar. 
