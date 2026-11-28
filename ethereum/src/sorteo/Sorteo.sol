// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

// ---------------------------------------------------------------------------
// E4 · Aleatoriedad on-chain y manipulacion de precio
// ---------------------------------------------------------------------------
// Fuente: Mastering Ethereum 2a ed., cap. 9, secciones Entropy Illusion (caso
// Fomo3D) y Price Manipulation (caso Mango Markets).
//
// Un sorteo que usa como "azar" el estado de un pool de liquidez (AMM). Ese
// estado es publico (cualquiera calcula el ganador antes de sortear) y es
// manipulable (un swap lo cambia y otro swap lo deshace, en la misma tx).
//
// El archivo tiene tres contratos:
//   - Pool:             infraestructura, un AMM minimo.
//   - SorteoVulnerable: el ejemplo minimo con la vulnerabilidad.
//   - SorteoFixed:      el fix.

// ---------------------------------------------------------------------------
// Infraestructura
// ---------------------------------------------------------------------------

///   Pool — AMM minimo ETH/TKN de producto constante (x * y = k)
///  Cualquiera puede comprar TKN con ETH o vender TKN por ETH.
///     Sin fees. Para no depender de un ERC-20, el propio pool lleva el
///         saldo de TKN de cada usuario en `tkn`.
contract Pool {
    uint256 public reservaEth;
    uint256 public reservaTkn = 1_000_000 ether;
    mapping(address => uint256) public tkn;

    error TransferenciaFallo();

    constructor() payable {
        reservaEth = msg.value;
    }

    /// TKN con el ETH enviado.
    function comprar() external payable returns (uint256 salida) {
        salida = (reservaTkn * msg.value) / (reservaEth + msg.value);
        reservaEth += msg.value;
        reservaTkn -= salida;
        tkn[msg.sender] += salida;
    }

    /// Vende `monto` TKN y recibe ETH.
    function vender(uint256 monto) external returns (uint256 salida) {
        tkn[msg.sender] -= monto;
        salida = (reservaEth * monto) / (reservaTkn + monto);
        reservaTkn += monto;
        reservaEth -= salida;
        (bool ok,) = msg.sender.call{value: salida}("");
        if (!ok) revert TransferenciaFallo();
    }
}

// ---------------------------------------------------------------------------
// Version vulnerable
// ---------------------------------------------------------------------------

/// SorteoVulnerable — sorteo con la "semilla" sacada de un pool
/// Cada ticket cuesta 1 ETH. Cualquiera puede llamar a `sortear()`: el ganador se lleva todo el pozo.
///     VULNERABLE. El ganador sale de un hash de las reservas del pool.
///         - Son publicas: el resultado se calcula antes de sortear.
///         - Son manipulables: un swap las cambia, y como pasan por keccak256,
///           cualquier cambio (aunque sea minimo) da un ganador distinto.
///         Restringir quien llama a `sortear()` no lo arregla: el atacante
///         puede poner su swap antes y despues de esa tx en el mismo bloque.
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

    ///  Comprar un ticket.
    function comprarTicket() external payable {
        if (msg.value != PRECIO_TICKET) revert MontoIncorrecto();
        if (ganador != address(0)) revert YaSorteado();
        jugadores.push(msg.sender);
        emit TicketComprado(msg.sender);
    }

    ///  Elegir al ganador y pagarle el pozo.
    function sortear() external {
        if (ganador != address(0)) revert YaSorteado();
        if (jugadores.length == 0) revert SinJugadores();

        // BUG: la "semilla" son las reservas del pool en este instante.
        uint256 semilla = uint256(keccak256(abi.encodePacked(pool.reservaEth(), pool.reservaTkn())));

        ganador = jugadores[semilla % jugadores.length];
        uint256 premio = address(this).balance;
        emit Sorteado(ganador, premio);

        (bool ok,) = ganador.call{value: premio}("");
        if (!ok) revert TransferenciaFallo();
    }
}

// ---------------------------------------------------------------------------
// Version arreglada
// ---------------------------------------------------------------------------

///   IVRF — proveedor de aleatoriedad verificable
///     En produccion es Chainlink VRF v2.5 (VRFConsumerBaseV2Plus): el numero
///         se genera off-chain y llega con una prueba criptografica que se
///         verifica on-chain, asi que nadie (ni el usuario, ni el validador, ni
///         el oraculo) puede elegirlo. Aca es una interfaz propia para que
///         compile sin dependencias; en los tests la implementa un mock.
interface IVRF {
    function pedirAleatoriedad() external returns (uint256 requestId);
}

///   SorteoFixed — el mismo sorteo, con la semilla de un VRF
///  Cada ticket cuesta 1 ETH. `sortear()` pide el numero aleatorio y el
///         ganador se define cuando el VRF responde.
///     Cambios respecto de SorteoVulnerable:
///         FIX 1. La semilla no sale de ningun dato on-chain: la entrega un VRF.
///         FIX 2. El sorteo pasa a ser en DOS transacciones: `sortear()` solo
///                pide el numero. En esa tx todavia no hay ganador, asi que el
///                ataque atomico ("muevo el pool, sorteo, y si no gano revierto")
///                no tiene que verificar.
///         FIX 3. Solo el VRF puede entregar el numero, y una sola vez.
///         FIX 4. Al pedir el numero se cierra la venta: la lista queda fija.
///
///         Impacto del fix:
///         - Prohibe un caso de uso legitimo: resolver el sorteo en la misma
///           transaccion (juegos instantaneos tipo "tira el dado y cobra").
///           Ahora hay que esperar unos bloques al callback del oraculo.
///         - Agrega una dependencia: si el VRF no responde nunca, el pozo queda
///           trabado. Un fix completo agregaria un plazo con reembolso.
///         - Es mas caro: la tarifa del VRF (LINK o ETH), el gas del callback y
///           el storage extra (`cerrado`, `requestId`).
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

    ///  Comprar un ticket. Solo mientras no se haya pedido el numero.
    function comprarTicket() external payable {
        if (msg.value != PRECIO_TICKET) revert MontoIncorrecto();
        if (cerrado) revert SorteoCerrado(); // FIX 4
        jugadores.push(msg.sender);
        emit TicketComprado(msg.sender);
    }

    ///  Paso 1: pedir el numero aleatorio. Todavia no hay ganador. (FIX 2)
    function sortear() external {
        if (cerrado) revert YaSorteado(); // FIX 3: no se puede volver a pedir
        if (jugadores.length == 0) revert SinJugadores();

        cerrado = true;
        requestId = vrf.pedirAleatoriedad();
        emit AleatoriedadPedida(requestId);
    }

    ///  Paso 2: el VRF entrega el numero en otra transaccion. (FIX 1)
    function recibirAleatoriedad(uint256 id, uint256 aleatorio) external soloVRF {
        if (!cerrado || id != requestId || ganador != address(0)) revert RequestInvalido();

        ganador = jugadores[aleatorio % jugadores.length];
        uint256 premio = address(this).balance;
        emit Sorteado(ganador, premio);

        (bool ok,) = ganador.call{value: premio}("");
        if (!ok) revert TransferenciaFallo();
    }
}
