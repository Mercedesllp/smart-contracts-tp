// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

// E4 - Aleatoriedad on-chain y manipulacion de precio

// Descripción:

// Un sorteo que usa como "azar" el estado de un pool de liquidez (AMM). Ese estado es publico (cualquiera calcula el ganador antes de sortear) y es manipulable (un swap lo cambia y otro swap lo deshace, en la misma tx).

// El archivo tiene tres contratos:
//   - Pool:             infraestructura, un AMM minimo.
//   - SorteoVulnerable: el ejemplo minimo con la vulnerabilidad.
//   - SorteoFixed:      el fix.

// Infraestructura

// Pool: AMM minimo ETH/TKN de producto constante (x * y = k).
// Cualquiera puede comprar TKN con ETH o vender TKN por ETH. Sin fees.
contract Pool {
    uint256 public reservaEth;
    uint256 public reservaTkn = 1_000_000 ether;
    mapping(address => uint256) public tkn;

    error TransferenciaFallo();

    constructor() payable {
        reservaEth = msg.value;
    }

    // Compra TKN con el ETH enviado.
    function comprar() external payable returns (uint256 salida) {
        salida = (reservaTkn * msg.value) / (reservaEth + msg.value);
        reservaEth += msg.value;
        reservaTkn -= salida;
        tkn[msg.sender] += salida;
    }

    // Vende `monto` TKN y recibe ETH.
    function vender(uint256 monto) external returns (uint256 salida) {
        tkn[msg.sender] -= monto;
        salida = (reservaEth * monto) / (reservaTkn + monto);
        reservaTkn += monto;
        reservaEth -= salida;
        (bool ok,) = msg.sender.call{value: salida}("");
        if (!ok) revert TransferenciaFallo();
    }
}

// La vulnerabilidad

// SorteoVulnerable: sorteo con la "semilla" sacada de un pool. Cada ticket cuesta 1 ETH. Cualquiera puede llamar a `sortear()` y el ganador se lleva todo el pozo.
// Vulnerabilidad: el ganador sale de un hash de las reservas del pool.
//   - Son publicas: el resultado se calcula antes de sortear.
//   - Son manipulables: un swap las cambia, y como pasan por keccak256, cualquier cambio (aunque sea minimo) da un ganador distinto.
contract SorteoVulnerable {
    uint256 public constant PRECIO_TICKET = 1 ether;

    Pool public immutable pool;
    address[] public jugadores;
    address public ganador;

    event TicketComprado(address indexed jugador);
    event Sorteado(address indexed ganador, uint256 premio);

    error MontoIncorrecto();
    error YaSorteado();
    error SinJugadores();
    error TransferenciaFallo();

    constructor(Pool _pool) {
        pool = _pool;
    }

    // Comprar un ticket.
    function comprarTicket() external payable {
        if (msg.value != PRECIO_TICKET) revert MontoIncorrecto();
        if (ganador != address(0)) revert YaSorteado();
        jugadores.push(msg.sender);
        emit TicketComprado(msg.sender);
    }

    // Elegir al ganador y pagarle el pozo.
    function sortear() external {
        if (ganador != address(0)) revert YaSorteado();
        if (jugadores.length == 0) revert SinJugadores();

        // La "semilla" son las reservas del pool en este instante.
        uint256 semilla = uint256(keccak256(abi.encodePacked(pool.reservaEth(), pool.reservaTkn())));

        ganador = jugadores[semilla % jugadores.length];
        uint256 premio = address(this).balance;
        emit Sorteado(ganador, premio);

        (bool ok,) = ganador.call{value: premio}("");
        if (!ok) revert TransferenciaFallo();
    }
}

// El fix (punto 5)

// IVRF (Verifiable Random Function): proveedor de aleatoriedad verificable. El numero se genera off-chain y llega con una prueba criptografica que se verifica on-chain, asi que nadie (ni el usuario, ni el validador, ni el oraculo) puede elegirlo. Aca es una interfaz propia para que compile sin dependencias; en los tests la implementa un mock.
interface IVRF {
    function pedirAleatoriedad() external returns (uint256 requestId);
}

// SorteoFixed: el mismo sorteo, con la semilla de un VRF.

// Cambios respecto de SorteoVulnerable:
//   - FIX 1. La semilla no sale de ningun dato on-chain: la entrega un VRF.
//   - FIX 2. El sorteo pasa a ser en dos transacciones: `sortear()` solo pide el numero. En esa tx todavia no hay ganador, asi que el ataque atomico ("muevo el pool, sorteo, y si no gano revierto") no tiene nada que verificar.
//   - FIX 3. Solo el VRF puede entregar el numero, y una sola vez.
//   - FIX 4. Al pedir el numero se cierra la venta: la lista queda fija.

contract SorteoFixed {
    uint256 public constant PRECIO_TICKET = 1 ether;

    IVRF public immutable vrf;
    address[] public jugadores;
    address public ganador;
    bool public cerrado;
    uint256 public requestId;

    event TicketComprado(address indexed jugador);
    event AleatoriedadPedida(uint256 indexed requestId);
    event Sorteado(address indexed ganador, uint256 premio);

    error MontoIncorrecto();
    error SorteoCerrado();
    error YaSorteado();
    error SinJugadores();
    error SoloVRF();
    error RequestInvalido();
    error TransferenciaFallo();

    constructor(IVRF _vrf) {
        vrf = _vrf;
    }

    modifier soloVRF() {
        if (msg.sender != address(vrf)) revert SoloVRF(); // FIX 3
        _;
    }

    // Comprar un ticket. Solo mientras no se haya pedido el numero.
    function comprarTicket() external payable {
        if (msg.value != PRECIO_TICKET) revert MontoIncorrecto();
        if (cerrado) revert SorteoCerrado(); // FIX 4
        jugadores.push(msg.sender);
        emit TicketComprado(msg.sender);
    }

    // Paso 1: pedir el numero aleatorio. Todavia no hay ganador. (FIX 2)
    function sortear() external {
        if (cerrado) revert YaSorteado(); // FIX 3: no se puede volver a pedir
        if (jugadores.length == 0) revert SinJugadores();

        cerrado = true;
        requestId = vrf.pedirAleatoriedad();
        emit AleatoriedadPedida(requestId);
    }

    // Paso 2: el VRF entrega el numero en otra transaccion. (FIX 1)
    function recibirAleatoriedad(uint256 id, uint256 aleatorio) external soloVRF {
        if (!cerrado || id != requestId || ganador != address(0)) revert RequestInvalido();

        ganador = jugadores[aleatorio % jugadores.length];
        uint256 premio = address(this).balance;
        emit Sorteado(ganador, premio);

        (bool ok,) = ganador.call{value: premio}("");
        if (!ok) revert TransferenciaFallo();
    }
}