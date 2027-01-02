<?php
// Settings of your Arion sync server. Keep this file when you update
// index.php. What is left out has the value shown here.
return [
    // Opens the page where you make invite codes: at least 10 characters.
    'password' => '',

    // How much room each person gets, in megabytes.
    'room' => 1000,

    // Where everything is kept. Best a folder that can't be reached from the
    // web, such as '/home/you/arion-data'.
    'data' => __DIR__ . '/data',
];
