 <?php

    if(isset($_GET['show_source'])){
        highlight_file(__FILE__);
        return;
    }

    // easy debug!
    error_reporting(-1);
    ini_set('display_errors', 'On');
        
    // get params
    $db_host = getenv('DB_HOST');
    $db_name = getenv('DB_DATABASE');
    $db_user = getenv('DB_USER');
    $db_pass = getenv('DB_PASSWORD');

    try {
        $conn = new PDO("mysql:host=$db_host;dbname=$db_name", $db_user, $db_pass);
        // set the PDO error mode to exception
        $conn->setAttribute(PDO::ATTR_ERRMODE, PDO::ERRMODE_EXCEPTION);
    } catch(PDOException $e) {
        echo 'Qualcosa di molto sbagliato è accaduto: ' . $e->getMessage();
    }

    if(isset($_POST['email']) && is_string($_POST['email'])){
        $email = $_POST['email'];

        $blacklist = array('SELECT', 'INSERT', 'UNION', 'DELETE', 'ALL', 'WHERE', 'FROM', 'FLAG', 'LIMIT', 'OFFSET');

        foreach ($blacklist as $blocked){
            $email = preg_replace("/$blocked/i", '', $email);
        }
        
        $query = "SELECT email FROM emails WHERE email = '$email'";
        
        // go query, execute!
        $stmt = $conn->query($query);
        $stmt->execute();
        $result = $stmt->fetch();
        $stmt->closeCursor();
        
        if($result !== false){
            $res = htmlspecialchars($result['email']);
            echo "La mail ($res) è già presente nel database!";
        } else {
            $stmt = $conn->prepare("INSERT INTO emails VALUES (:email)");
            $stmt->bindParam(":email", $email, PDO::PARAM_STR);
            $stmt->execute();
            echo "La mail è stata inserita nel database!";
        }
    }
?> 
