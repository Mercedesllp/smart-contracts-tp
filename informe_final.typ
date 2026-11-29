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

*Aleatoriedad.* Sí tiene análogo, y en cierto modo es peor. En Cardano un validator de Aiken ni siquiera tiene de dónde sacar azar: solo ve la transacción que lo gasta (inputs, outputs, firmantes, redeemer y el rango de validez), y no hay hash de bloque ni timestamp exacto. El problema es que todo eso lo elige quien arma la transacción, así que si el validator saca un "azar" de ahí, el atacante simplemente arma la transacción con los valores que lo hacen ganar. Y como puede simularla antes de mandarla, sabe el resultado de antemano y solo envía la que le sirve. La solución es la misma que en Ethereum: un oráculo que firme el número, o commit-reveal.

*Manipulación de precio.* También tiene análogo, pero con otra forma. Un validator puede leer el UTxO de un pool de un DEX como `reference input` y confiar en ese precio, igual que en Ethereum. La diferencia es que acá no se puede mover el pool, leer el precio y deshacerlo todo dentro de una sola transacción, porque una transacción solo puede leer UTxOs que ya existían antes de ella. Para manipular el precio hacen falta varias transacciones (mover, usar el precio inflado, deshacer), que es más trabajoso y más riesgoso, aunque no imposible. Y aparece un problema propio de Cardano: si el validator no verifica que ese UTxO es el verdadero (por ejemplo, con un NFT que solo el protocolo puede emitir), el atacante no necesita mover el mercado, directamente crea un UTxO falso con el precio que quiera (C1).
